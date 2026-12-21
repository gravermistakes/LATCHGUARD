#!/usr/bin/perl
# Fault injection for the hook/service boundary of R0, P0, O0 and H0.
# A disposable plugin replaces the private service with lib/fault_peer.pl,
# configured by mode.txt. Every protocol, verdict, timeout and crash failure
# must fail closed as "authorization unavailable", and a timed-out peer must
# not outlive the hook.
use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use Time::HiRes qw(time sleep);
use Latchguard;

my @MODES = qw(
    timeout crash exit-silent
    disconnect-init malformed-init empty-init wrong-id-init bad-version missing-server-info
    disconnect malformed empty-content error-flag unexpected explicit-allow extra-block
    wrong-id jsonrpc-error structured
    bad-prefix bad-decision bad-hook-event extra-denial-key extra-top-key wrong-content-type
);

sub process_alive {
    my ($pid) = @_;
    open(my $fh, '<', "/proc/$pid/stat") or return 0;
    my $stat = <$fh>;
    close($fh);
    return 0 unless defined $stat;
    return 1 unless $stat =~ /\)\s+(\S)/;
    my $state = $1;
    return ($state eq 'Z' || $state eq 'X') ? 0 : 1;
}

sub fault_plugin {
    my ($impl, $mode) = @_;
    my $plugin = Latchguard::install($impl);
    my $service = "$plugin->{root}/bin/latchguard-mcp";
    unlink($service) or die "unlink $service: $!";
    Latchguard::copy_file("$FindBin::Bin/lib/fault_peer.pl", $service);
    open(my $mode_file, '>', "$plugin->{root}/bin/mode.txt") or die $!;
    print {$mode_file} $mode;
    close($mode_file);
    return $plugin;
}

for my $impl (@Latchguard::IMPLS) {
    subtest $impl => sub {
        for my $mode (@MODES) {
            my $plugin = fault_plugin($impl, $mode);
            my $start = time;
            my ($code, $out, $err) = Latchguard::run_hook($plugin,
                Latchguard::event(command => 'pwd'), timeout => 15);
            my $elapsed = time - $start;
            if ($impl eq 'R0' && $mode eq 'bad-version') {
                TODO: {
                    local $TODO = 'R0 baseline deviation: rmcp client accepts an unknown server protocolVersion; production Rust is not modified';
                    is_deeply([$code, $out, $err], [Latchguard::unavailable()],
                        "fault mode $mode closes as unavailable");
                }
            } else {
                is_deeply([$code, $out, $err], [Latchguard::unavailable()],
                    "fault mode $mode closes as unavailable");
            }
            if ($mode eq 'timeout') {
                cmp_ok($elapsed, '>=', 6.8, 'timeout mode waits for the eight-second deadline');
                cmp_ok($elapsed, '<=', 11.5, 'timeout mode ends near the eight-second deadline');
                my $pid_file = "$plugin->{root}/bin/fault.pid";
                ok(-f $pid_file, 'timeout peer recorded its pid');
                my $peer_pid;
                if (open(my $fh, '<', $pid_file)) {
                    $peer_pid = <$fh>;
                    chomp($peer_pid) if defined $peer_pid;
                    close($fh);
                }
                ok(defined $peer_pid && $peer_pid =~ /^\d+$/, 'timeout peer pid is readable');
                if (defined $peer_pid && $peer_pid =~ /^\d+$/) {
                    sleep(0.3);
                    ok(!process_alive($peer_pid), 'timed-out peer process did not survive the hook');
                }
            }
        }

        # R0/O0/H0 require structuredContent to be absent. P0 accepts JSON
        # null as absent; that baseline leniency is documented in DECISIONS.md.
        {
            my $plugin = fault_plugin($impl, 'structured-null');
            my ($code, $out, $err) = Latchguard::run_hook($plugin,
                Latchguard::event(command => 'pwd'));
            if ($impl eq 'P0') {
                is_deeply([$code, $out, $err], [Latchguard::permit()],
                    'P0 baseline accepts structuredContent null (differs from R0)');
            } else {
                is_deeply([$code, $out, $err], [Latchguard::unavailable()],
                    'structuredContent null rejected');
            }
        }
        # Candidate-specific 256 KiB response-line bound (excluding newline).
        if ($impl ne 'R0' && $impl ne 'P0') {
            for my $case ([262143, 'accepted below bound', 1],
                          [262144, 'accepted at exact bound', 1],
                          [262145, 'rejected over bound', 0]) {
                my ($size, $label, $ok) = @$case;
                my $plugin = fault_plugin($impl, "long-$size");
                my ($code, $out, $err) = Latchguard::run_hook($plugin,
                    Latchguard::event(command => 'pwd'));
                my $expected = $ok ? [Latchguard::permit()] : [Latchguard::unavailable()];
                is_deeply([$code, $out, $err], $expected,
                    "response line $size bytes $label");
            }
        }

        # Invalid UTF-8 in a service reply must fail closed for strict
        # implementations even when it appears in an ignored field or after
        # the fixed denial prefix.
        if ($impl ne 'R0' && $impl ne 'P0') {
            for my $mode (qw(invalid-utf8-extra invalid-utf8-denial)) {
                my $plugin = fault_plugin($impl, $mode);
                my ($code, $out, $err) = Latchguard::run_hook($plugin,
                    Latchguard::event(command => 'pwd'));
                is_deeply([$code, $out, $err], [Latchguard::unavailable()],
                    "fault mode $mode closes as unavailable");
            }
        }

        # Missing and non-executable private service.
        {
            my $plugin = Latchguard::install($impl);
            unlink("$plugin->{root}/bin/latchguard-mcp") or die $!;
            my ($code, $out, $err) = Latchguard::run_hook($plugin,
                Latchguard::event(command => 'pwd'));
            is_deeply([$code, $out, $err], [Latchguard::unavailable()],
                'missing service executable fails closed');
        }
        {
            my $plugin = Latchguard::install($impl);
            chmod 0644, "$plugin->{root}/bin/latchguard-mcp" or die $!;
            my ($code, $out, $err) = Latchguard::run_hook($plugin,
                Latchguard::event(command => 'pwd'));
            is_deeply([$code, $out, $err], [Latchguard::unavailable()],
                'non-executable service fails closed');
        }
        if ($impl eq 'P0') {
            # The unmodified SWI shell launcher exits 127 when swipl is absent;
            # it never permits. The exit code differs from the canonical 2 and is
            # recorded as a baseline deviation in DECISIONS.md.
            my $plugin = Latchguard::install($impl);
            my ($code, $out, $err) = Latchguard::run_hook($plugin,
                Latchguard::event(command => 'pwd'), env => { PATH => '/usr/bin:/bin' });
            cmp_ok($code, '!=', 0, 'missing SWI-Prolog runtime never permits');
            is($out, '', 'missing SWI-Prolog runtime has empty stdout');
            ok(length($err) > 0, 'missing SWI-Prolog runtime reports an error');
        }
        done_testing();
    };
}

done_testing();
