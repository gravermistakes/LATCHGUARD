#!/usr/bin/perl
# Idle and peak resident memory for the persistent private service process of
# each configuration. Reads /proc/<pid>/status (VmRSS and VmHWM). Engine child
# processes used by isolated T1/X1/D0 configurations are not included.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../tests/lib";
use Latchguard;

sub proc_status {
    my ($pid) = @_;
    my %values;
    open(my $fh, '<', "/proc/$pid/status") or return %values;
    while (my $line = <$fh>) {
        if ($line =~ /^(VmRSS|VmHWM):\s+(\d+)\s+kB/) {
            $values{$1} = $2;
        }
    }
    close($fh);
    return %values;
}

my @impls = $ENV{TREEHALLA_IMPLS} ? split(/,/, $ENV{TREEHALLA_IMPLS})
    : qw(R0 R1 R2 R3 P0 O0 H0 T1 T2 X1 X2 D0);
print "configuration,idle_rss_kb,peak_rss_kb,retained_rss_kb\n";
for my $impl (@impls) {
    my $plugin = Latchguard::install($impl);
    my $session = Latchguard::mcp_start($plugin->{mcp});
    my $init = Latchguard::mcp_initialize($session);
    die "initialize failed for $impl\n" unless ref($init) eq 'HASH' && ref($init->{result}) eq 'HASH';
    my %idle = proc_status($session->{pid});
    for my $round (1 .. 20) {
        Latchguard::mcp_call($session, 10 + $round, { tool_name => 'Bash', command => $round % 2 ? 'pwd' : 'ls' });
    }
    my %peak = proc_status($session->{pid});
    Latchguard::mcp_close($session);
    printf "%s,%s,%s,%s\n", $impl, $idle{VmRSS} // 0, $peak{VmHWM} // 0, $peak{VmRSS} // 0;
}
