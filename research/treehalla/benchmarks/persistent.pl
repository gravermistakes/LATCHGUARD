#!/usr/bin/perl
# Persistent-service authorization latency for every configured implementation.
# Runs one initialized MCP session per configuration and sends permit, deny and
# unavailable calls over the same stdio connection. Output is raw CSV.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../tests/lib";
use Latchguard;
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

my $samples = $ENV{TREEHALLA_PERSISTENT_SAMPLES} || 200;
my @impls = $ENV{TREEHALLA_IMPLS} ? split(/,/, $ENV{TREEHALLA_IMPLS})
    : qw(R0 R1 R2 R3 P0 O0 H0 T1 T2 X1 X2 D0);
print "configuration,workload,sample,milliseconds\n";

for my $impl (@impls) {
    my $plugin = Latchguard::install($impl);
    my $session = Latchguard::mcp_start($plugin->{mcp});
    my $init = Latchguard::mcp_initialize($session);
    die "initialize failed for $impl\n" unless ref($init) eq 'HASH' && ref($init->{result}) eq 'HASH';
    for my $warm (1 .. 5) {
        my $reply = Latchguard::mcp_call($session, 0, { tool_name => 'Bash', command => 'pwd' });
        die "warmup failed for $impl\n" unless Latchguard::result_text($reply) eq '{}';
    }

    for my $work ('permit', 'deny') {
        my $command = $work eq 'permit' ? 'pwd' : 'ls';
        for my $sample (1 .. $samples) {
            my $start = clock_gettime(CLOCK_MONOTONIC);
            my $reply = Latchguard::mcp_call($session, 1000 + $sample, { tool_name => 'Bash', command => $command });
            my $elapsed = 1000 * (clock_gettime(CLOCK_MONOTONIC) - $start);
            my $text = Latchguard::result_text($reply);
            if ($work eq 'permit') {
                die "permit failed for $impl\n" unless defined $text && $text eq '{}';
            } else {
                die "deny failed for $impl\n" unless defined $text && $text ne '{}' && $text =~ /"permissionDecision":"deny"/;
            }
            print "$impl,$work,$sample,$elapsed\n";
        }
    }

    Latchguard::write_policy($plugin, '{');
    for my $sample (1 .. $samples) {
        my $start = clock_gettime(CLOCK_MONOTONIC);
        my $reply = Latchguard::mcp_call($session, 5000 + $sample, { tool_name => 'Bash', command => 'pwd' });
        my $elapsed = 1000 * (clock_gettime(CLOCK_MONOTONIC) - $start);
        die "unavailable failed for $impl\n"
            unless ref($reply) eq 'HASH' && ref($reply->{error}) eq 'HASH' && $reply->{error}{code} == -32603;
        print "$impl,unavailable,$sample,$elapsed\n";
    }
    Latchguard::mcp_close($session);
}
