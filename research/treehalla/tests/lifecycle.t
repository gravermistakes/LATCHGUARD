#!/usr/bin/perl
# Lifecycle tests: repeated requests without stale state, policy replacement by
# rename, four-decision persistent session, concurrent hook execution and absence
# of leaked private-service processes for R0, P0, O0 and H0.
use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use File::Temp qw(tempdir);
use JSON::PP qw(decode_json);
use POSIX ();
use Time::HiRes qw(sleep);
use Latchguard;

my @EXAMPLE = Latchguard::example_allow();

sub service_pids_for_root {
    my ($root) = @_;
    my @found;
    opendir(my $proc, '/proc') or return @found;
    for my $entry (readdir($proc)) {
        next unless $entry =~ /^\d+$/;
        open(my $cmdline, '<', "/proc/$entry/cmdline") or next;
        local $/;
        my $command = <$cmdline>;
        close($cmdline);
        next unless defined $command;
        push @found, $entry if index($command, $root) >= 0;
    }
    closedir($proc);
    return @found;
}

for my $impl (@Latchguard::IMPLS) {
    subtest $impl => sub {
        # Repeated hook calls do not leak a private-service process.
        {
            my $plugin = Latchguard::install($impl);
            for my $round (1 .. 5) {
                my ($code, $out, $err) = Latchguard::run_hook($plugin,
                    Latchguard::event(command => $round % 2 ? 'pwd' : 'ls'));
                my $expected = $round % 2 ? [Latchguard::permit()] : [Latchguard::deny(@EXAMPLE)];
                is_deeply([$code, $out, $err], $expected, "sequential hook round $round");
            }
            my ($code, $out, $err) = Latchguard::run_command($plugin->{mcp}, ['--scope'], '');
            is($code, 0, 'scope notice command succeeds');
            sleep(0.2);
            my @leftovers = service_pids_for_root($plugin->{root});
            is(scalar(@leftovers), 0, 'no private-service process remains after hooks and --scope');
        }

        # Policy replacement by atomic rename is observed on the next request.
        {
            my $plugin = Latchguard::install($impl, policy => Latchguard::policy_text('pwd'));
            my ($code, $out, $err) = Latchguard::run_hook($plugin,
                Latchguard::event(command => 'pwd'));
            is_deeply([$code, $out, $err], [Latchguard::permit()], 'rename test initial permit');
            my $temporary = "$plugin->{root}/policy.json.next";
            open(my $fh, '>:raw', $temporary) or die $!;
            print {$fh} Latchguard::policy_text();
            close($fh);
            rename($temporary, $plugin->{policy}) or die $!;
            ($code, $out, $err) = Latchguard::run_hook($plugin,
                Latchguard::event(command => 'pwd'));
            is_deeply([$code, $out, $err], [Latchguard::deny()], 'rename revocation observed immediately');
        }

        # Four-decision persistent service session: permit, deny, unavailable, permit.
        {
            my $plugin = Latchguard::install($impl, policy => Latchguard::policy_text('pwd'));
            my $session = Latchguard::mcp_start($plugin->{mcp});
            Latchguard::mcp_initialize($session);
            my $permit = Latchguard::mcp_call($session, 1, { tool_name => 'Bash', command => 'pwd' });
            is(Latchguard::result_text($permit), '{}', 'session: permit decision');
            my $deny = Latchguard::mcp_call($session, 2, { tool_name => 'Bash', command => 'ls' });
            my $denied = eval { decode_json(Latchguard::result_text($deny)) };
            is($denied->{hookSpecificOutput}{permissionDecision}, 'deny', 'session: deny decision');
            Latchguard::write_policy($plugin, '{');
            my $unavailable = Latchguard::mcp_call($session, 3, { tool_name => 'Bash', command => 'pwd' });
            is($unavailable->{error}{code}, -32603, 'session: unavailable decision');
            Latchguard::write_policy($plugin, Latchguard::policy_text('pwd'));
            my $recovered = Latchguard::mcp_call($session, 4, { tool_name => 'Bash', command => 'pwd' });
            is(Latchguard::result_text($recovered), '{}', 'session: permit after recovery');
            my ($exited) = Latchguard::mcp_close($session);
            ok($exited, 'session exits cleanly on EOF');
        }

        # Interleaved independent plugin roots keep separate policies.
        {
            my $first = Latchguard::install($impl, policy => Latchguard::policy_text('pwd'));
            my $second = Latchguard::install($impl, policy => Latchguard::policy_text('printf LATCHGUARD_OK'));
            for my $round (1 .. 3) {
                my ($code, $out, $err) = Latchguard::run_hook($first,
                    Latchguard::event(command => 'pwd'));
                is_deeply([$code, $out, $err], [Latchguard::permit()], "separate root A round $round");
                ($code, $out, $err) = Latchguard::run_hook($second,
                    Latchguard::event(command => 'pwd'));
                is_deeply([$code, $out, $err], [Latchguard::deny('printf LATCHGUARD_OK')],
                    "separate root B round $round");
            }
        }

        # Concurrent hook executions on one installation.
        {
            my $plugin = Latchguard::install($impl);
            my $scratch = tempdir(CLEANUP => 1);
            my @workers;
            for my $index (0 .. 7) {
                my $input_file = "$scratch/in$index";
                open(my $in, '>:raw', $input_file) or die $!;
                print {$in} Latchguard::event(command => $index % 2 ? 'pwd' : 'ls');
                close($in);
                my $output_file = "$scratch/out$index";
                my $error_file = "$scratch/err$index";
                my $pid = fork();
                die "fork: $!" unless defined $pid;
                if ($pid == 0) {
                    open(STDIN, '<', $input_file) or POSIX::_exit(127);
                    open(STDOUT, '>', $output_file) or POSIX::_exit(127);
                    open(STDERR, '>', $error_file) or POSIX::_exit(127);
                    exec { $plugin->{hook} } $plugin->{hook} or POSIX::_exit(127);
                }
                push @workers, [$pid, $index, $output_file, $error_file];
            }
            for my $worker (@workers) {
                my ($pid, $index, $output_file, $error_file) = @$worker;
                waitpid($pid, 0);
                my $status = $?;
                my $code = (($status & 127) ? 128 + ($status & 127) : ($status >> 8));
                my $out = do { local $/; open(my $fh, '<:raw', $output_file) or die $!; <$fh> };
                my $err = do { local $/; open(my $fh, '<:raw', $error_file) or die $!; <$fh> };
                my $expected = $index % 2 ? [Latchguard::permit()] : [Latchguard::deny(@EXAMPLE)];
                is_deeply([$code, $out, $err], $expected, "concurrent hook worker $index");
            }
            sleep(0.2);
            my @leftovers = service_pids_for_root($plugin->{root});
            is(scalar(@leftovers), 0, 'no service process remains after concurrent hooks');
        }

        done_testing();
    };
}

done_testing();
