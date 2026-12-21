# Shared harness for independent Perl conformance tests (core modules only).
#
# Installs disposable plugin trees for the four compared implementations and
# runs hooks and MCP services as black boxes. Expected outcomes are fixed
# fixtures derived from the authorization contract, never from a candidate.
package Latchguard;

use strict;
use warnings;

use Cwd qw(abs_path);
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use IO::Select;
use IPC::Open3;
use JSON::PP qw(encode_json decode_json);
use POSIX ();
use Symbol qw(gensym);
use Time::HiRes qw(time);

our @ALL_IMPLS = qw(R0 P0 O0 H0 R2 R3 T1 T2 X1 X2 D0);
our @IMPLS = $ENV{TREEHALLA_IMPLS}
    ? split(/,/, $ENV{TREEHALLA_IMPLS})
    : @ALL_IMPLS;

our $SCOPE_PREFIX = 'LATCHGUARD: outside authorized scope.';
our $UNAVAILABLE = 'LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized.';
our $EVENT_LIMIT = 1024 * 1024;
our $POLICY_LIMIT = 65536;

sub repo_root {
    abs_path(dirname(__FILE__) . '/../../../..');
}

sub dirname {
    my ($path) = @_;
    $path =~ s{/[^/]*$}{};
    return $path;
}

sub copy_file {
    my ($from, $to) = @_;
    copy($from, $to) or die "copy $from -> $to failed: $!";
    chmod 0755, $to or die "chmod $to: $!";
}

sub copy_tree {
    my ($from, $to) = @_;
    make_path($to);
    opendir(my $dh, $from) or die "opendir $from: $!";
    for my $entry (sort readdir($dh)) {
        next if $entry eq '.' || $entry eq '..';
        my $source = "$from/$entry";
        my $target = "$to/$entry";
        if (-d $source) {
            copy_tree($source, $target);
        } else {
            copy($source, $target) or die "copy $source -> $target failed: $!";
        }
    }
    closedir($dh);
}

my $cache_root;

sub cached_binary {
    my ($impl, $name) = @_;
    if (!defined $cache_root) {
        $cache_root = tempdir(CLEANUP => 1);
    }
    my $directory = "$cache_root/$impl";
    make_path($directory) unless -d $directory;
    my $cached = "$directory/$name";
    unless (-e $cached) {
        copy_file(source_dir($impl) . "/$name", $cached);
    }
    return $cached;
}

sub impl_root {
    my ($impl) = @_;
    my $root = repo_root();
    return "$root/latchguard" if $impl eq 'R0' || $impl eq 'R1';
    return "$root/latchguard-swipl" if $impl eq 'P0';
    return "$root/research/treehalla/odin" if $impl eq 'O0';
    return "$root/research/treehalla/controls/haskell" if $impl eq 'H0';
    return "$root/research/treehalla/controls/rust-min" if $impl eq 'R2';
    return "$root/research/treehalla/controls/rust-trealla" if $impl eq 'R3';
    return "$root/research/treehalla/configs/$impl" if $impl =~ /^(?:T1|T2|X1|X2|D0)$/;
    die "unknown implementation $impl";
}

sub source_dir {
    my ($impl) = @_;
    my $root = repo_root();
    return "$root/latchguard/target/debug" if $impl eq 'R0';
    return "$root/latchguard/target/release" if $impl eq 'R1';
    return impl_root($impl) . '/bin';
}

sub require_built {
    my ($impl) = @_;
    my $dir = source_dir($impl);
    for my $name (qw(latchguard-hook latchguard-mcp)) {
        die "$impl binary missing: $dir/$name (build it first)\n" unless -x "$dir/$name";
    }
    return $dir;
}

# Installs a disposable plugin:
#   <root>/bin/latchguard-hook    from $hook_impl
#   <root>/bin/latchguard-mcp     from $service_impl
#   <root>/prolog/...             when either side is P0
#   <root>/policy.json            from policy (raw bytes); absent when policy => undef
sub install {
    my ($hook_impl, %opt) = @_;
    my $service_impl = $opt{service} // $hook_impl;
    require_built($hook_impl);
    require_built($service_impl);
    my $root = tempdir(CLEANUP => 1);
    make_path("$root/bin");
    for my $item ([$hook_impl, 'latchguard-hook'], [$service_impl, 'latchguard-mcp']) {
        my ($impl, $name) = @$item;
        my $source = cached_binary($impl, $name);
        my $target = "$root/bin/$name";
        if (!link($source, $target)) {
            copy_file($source, $target);
        }
        chmod 0755, $target or die "chmod $target: $!";
    }
    if ($hook_impl eq 'P0' || $service_impl eq 'P0') {
        copy_tree(repo_root() . '/latchguard-swipl/prolog', "$root/prolog");
    }
    for my $side ($hook_impl, $service_impl) {
        next if $side eq 'R0' || $side eq 'R1' || $side eq 'P0';
        my $base = impl_root($side);
        for my $sub (qw(prolog datalog)) {
            if (-d "$base/$sub" && !-d "$root/$sub") {
                copy_tree("$base/$sub", "$root/$sub");
            }
        }
    }
    if (exists $opt{policy}) {
        if (defined $opt{policy}) {
            open(my $fh, '>:raw', "$root/policy.json") or die $!;
            print {$fh} $opt{policy};
            close($fh);
        }
    } elsif ($opt{default_policy} // 1) {
        write_policy($root, example_policy_text());
    }
    return {
        impl   => $hook_impl,
        service_impl => $service_impl,
        root   => $root,
        hook   => "$root/bin/latchguard-hook",
        mcp    => "$root/bin/latchguard-mcp",
        policy => "$root/policy.json",
    };
}

sub write_policy {
    my ($plugin_or_root, $text) = @_;
    my $root = ref($plugin_or_root) ? $plugin_or_root->{root} : $plugin_or_root;
    open(my $fh, '>:raw', "$root/policy.json") or die $!;
    print {$fh} $text;
    close($fh);
}

sub example_allow {
    return ('pwd', 'git status', 'git status --short', 'printf LATCHGUARD_OK');
}

sub example_policy_text {
    return '{"version":1,"allow":["pwd","git status","git status --short","printf LATCHGUARD_OK"]}';
}

sub policy_text {
    my (@allow) = @_;
    return encode_json({ version => 1, allow => \@allow });
}

sub scope_message {
    my (@allow) = @_;
    return "$SCOPE_PREFIX Permitted: none." unless @allow;
    my @shown = @allow > 8 ? @allow[0 .. 7] : @allow;
    my $message = $SCOPE_PREFIX . ' Permitted: ' . join(', ', @shown);
    $message .= ' (+' . (scalar(@allow) - scalar(@shown)) . ' more)' if @allow > 8;
    return $message . '.';
}

sub notice_for {
    my (@allow) = @_;
    return 'Latchguard restricts executable tool calls. Authorized: none. Ask the operator for expanded scope.'
        unless @allow;
    return 'Latchguard restricts executable tool calls. Authorized: '
        . join(', ', @allow) . '. Ask the operator for expanded scope.';
}

sub deny {
    my (@allow) = @_;
    return (2, '', scope_message(@allow) . "\n");
}

sub permit {
    return (0, "{}\n", '');
}

sub unavailable {
    return (2, '', "$UNAVAILABLE\n");
}

# Builds a PreToolUse event. Keys are present only when passed:
#   event(command => 'pwd')                  standard Bash event
#   event(tool => 'Read', input => {})       any tool name / tool_input
#   event(tool => undef)                     tool_name = null
#   event(missing => 'tool_input')           field omitted
#   event(hook_event => 'PostToolUse')
#   event(extra => { ignored => [1, 2] })
sub event {
    my (%args) = @_;
    my %event = (hook_event_name => 'PreToolUse', tool_name => 'Bash', tool_input => {});
    if (exists $args{hook_event}) {
        $event{hook_event_name} = $args{hook_event};
    }
    if (exists $args{tool}) {
        $event{tool_name} = $args{tool};
    }
    if (exists $args{input}) {
        $event{tool_input} = $args{input};
    }
    if (exists $args{command}) {
        $event{tool_input}{command} = $args{command} if ref($event{tool_input}) eq 'HASH';
    }
    if (exists $args{extra} && ref($args{extra}) eq 'HASH') {
        @event{keys %{$args{extra}}} = values %{$args{extra}};
    }
    if (defined $args{missing}) {
        delete $event{$args{missing}};
    }
    return encode_json(\%event);
}

# Runs a command with optional standard input and returns
# ($exit_code, $stdout_bytes, $stderr_bytes). Exit code -1 marks a timeout.
sub run_command {
    my ($command, $args, $input, %opt) = @_;
    $args //= [];
    $input = '' unless defined $input;
    my $timeout = $opt{timeout} // 15;
    my ($in_r, $in_w, $out_r, $out_w, $err_r, $err_w);
    pipe($in_r, $in_w) or die "pipe: $!";
    pipe($out_r, $out_w) or die "pipe: $!";
    pipe($err_r, $err_w) or die "pipe: $!";
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if ($pid == 0) {
        close $in_w;
        close $out_r;
        close $err_r;
        open(STDIN, '<&', $in_r) or POSIX::_exit(127);
        open(STDOUT, '>&', $out_w) or POSIX::_exit(127);
        open(STDERR, '>&', $err_w) or POSIX::_exit(127);
        close $in_r;
        close $out_w;
        close $err_w;
        if ($opt{cwd}) {
            chdir($opt{cwd}) or POSIX::_exit(127);
        }
        if ($opt{env}) {
            @ENV{keys %{$opt{env}}} = values %{$opt{env}};
        }
        exec { $command } $command, @$args or POSIX::_exit(127);
    }
    close $in_r;
    close $out_w;
    close $err_w;
    binmode($in_w);
    binmode($out_r);
    binmode($err_r);
    my ($out, $err) = ('', '');
    my $offset = 0;
    my @reads = ($out_r, $err_r);
    my @writes = length($input) ? ($in_w) : ();
    close($in_w) unless @writes;
    my $deadline = time + $timeout;
    my $timed_out = 0;
    while (@reads || @writes) {
        my $remaining = $deadline - time;
        if ($remaining <= 0) {
            $timed_out = 1;
            last;
        }
        my ($ready_r, $ready_w) = IO::Select->select(
            IO::Select->new(@reads),
            @writes ? IO::Select->new(@writes) : undef,
            undef,
            $remaining,
        );
        for my $handle (@{$ready_w || []}) {
            my $chunk = substr($input, $offset, 4096);
            my $written = syswrite($handle, $chunk);
            if (!defined $written) {
                if ($!{EPIPE}) {
                    close($in_w);
                    @writes = ();
                    next;
                }
                die "write to stdin failed: $!";
            }
            $offset += $written;
            if ($offset >= length($input)) {
                close($in_w);
                @writes = ();
            }
        }
        for my $handle (@{$ready_r || []}) {
            my $chunk = '';
            my $n = sysread($handle, $chunk, 8192);
            if (!defined $n || $n == 0) {
                close($handle);
                @reads = grep { $_ != $handle } @reads;
            } elsif ($handle == $out_r) {
                $out .= $chunk;
            } else {
                $err .= $chunk;
            }
        }
    }
    if ($timed_out) {
        kill 'KILL', $pid;
        waitpid($pid, 0);
        close($out_r);
        close($err_r);
        return (-1, $out, $err);
    }
    waitpid($pid, 0);
    my $status = $?;
    my $code = ($status & 127) ? 128 + ($status & 127) : ($status >> 8);
    return ($code, $out, $err);
}

sub run_hook {
    my ($plugin, $input, %opt) = @_;
    return run_command($plugin->{hook}, [], $input, %opt);
}

# Starts a private service for a persistent JSON-RPC session.
sub mcp_start {
    my ($binary, %opt) = @_;
    my ($in, $out);
    my $err = gensym;
    my $pid = open3($in, $out, $err, $binary);
    binmode($in);
    binmode($out);
    binmode($err);
    return {
        binary => $binary,
        pid    => $pid,
        in     => $in,
        out    => $out,
        err    => $err,
        buf    => '',
        cwd    => $opt{cwd},
    };
}

sub mcp_send_raw {
    my ($session, $line) = @_;
    return if $session->{in_closed};
    my $data = $line . "\n";
    my $offset = 0;
    while ($offset < length($data)) {
        my $written = syswrite($session->{in}, $data, 4096, $offset);
        if (!defined $written) {
            if ($!{EPIPE}) {
                close($session->{in});
                $session->{in_closed} = 1;
                return;
            }
            die "mcp write failed: $!";
        }
        $offset += $written;
    }
}

sub mcp_send {
    my ($session, $object) = @_;
    mcp_send_raw($session, encode_json($object));
}

sub mcp_read_line {
    my ($session, $timeout) = @_;
    $timeout //= 10;
    my $deadline = time + $timeout;
    while (1) {
        my $index = index($session->{buf}, "\n");
        if ($index >= 0) {
            my $line = substr($session->{buf}, 0, $index);
            substr($session->{buf}, 0, $index + 1, '');
            return $line;
        }
        my $remaining = $deadline - time;
        return undef if $remaining <= 0;
        my $selector = IO::Select->new($session->{out});
        return undef unless $selector->can_read($remaining);
        my $chunk = '';
        my $n = sysread($session->{out}, $chunk, 8192);
        return undef unless defined $n && $n > 0;
        $session->{buf} .= $chunk;
    }
}

sub mcp_request {
    my ($session, $object) = @_;
    mcp_send($session, $object);
    my $line = mcp_read_line($session);
    return undef unless defined $line;
    return eval { decode_json($line) };
}

sub mcp_initialize {
    my ($session, $version) = @_;
    $version //= '2025-11-25';
    my $reply = mcp_request($session, {
        jsonrpc => '2.0',
        id      => 0,
        method  => 'initialize',
        params  => {
            protocolVersion => $version,
            capabilities    => {},
            clientInfo      => { name => 'conformance', version => '1' },
        },
    });
    mcp_send($session, { jsonrpc => '2.0', method => 'notifications/initialized' });
    return $reply;
}

sub mcp_call {
    my ($session, $number, $arguments) = @_;
    return mcp_request($session, {
        jsonrpc => '2.0',
        id      => $number,
        method  => 'tools/call',
        params  => { name => 'authorize', arguments => $arguments },
    });
}

sub mcp_drain {
    my ($session, $seconds) = @_;
    $seconds //= 0.7;
    my @lines;
    my $deadline = time + $seconds;
    while (1) {
        while ((my $index = index($session->{buf}, "\n")) >= 0) {
            push @lines, substr($session->{buf}, 0, $index);
            substr($session->{buf}, 0, $index + 1, '');
        }
        my $remaining = $deadline - time;
        last if $remaining <= 0;
        my $selector = IO::Select->new($session->{out});
        last unless $selector->can_read($remaining);
        my $chunk = '';
        my $n = sysread($session->{out}, $chunk, 8192);
        last unless defined $n && $n > 0;
        $session->{buf} .= $chunk;
    }
    return @lines;
}

sub mcp_close {
    my ($session, $timeout) = @_;
    $timeout //= 4;
    close($session->{in}) unless $session->{in_closed};
    my $deadline = time + $timeout;
    my $exited = 0;
    while (time < $deadline) {
        my $result = waitpid($session->{pid}, POSIX::WNOHANG());
        if ($result == $session->{pid} || $result == -1) {
            $exited = 1;
            last;
        }
        select(undef, undef, undef, 0.01);
    }
    if (!$exited) {
        kill 'KILL', $session->{pid};
        waitpid($session->{pid}, 0);
    }
    my $status = $?;
    close($session->{out});
    close($session->{err});
    return ($exited, $status);
}

# Decodes the text payload of a tools/call result.
sub result_text {
    my ($reply) = @_;
    return undef unless ref($reply) eq 'HASH';
    return undef unless ref($reply->{result}) eq 'HASH';
    my $content = $reply->{result}{content};
    return undef unless ref($content) eq 'ARRAY' && @$content == 1;
    return undef unless ref($content->[0]) eq 'HASH' && ($content->[0]{type} // '') eq 'text';
    return $content->[0]{text};
}

1;
