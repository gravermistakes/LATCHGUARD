#!/usr/bin/perl
# Summarize raw CSV from benchmarks/run.pl or benchmarks/persistent.pl.
# Usage: perl summarize.pl <raw.csv> > summary.csv
use strict;
use warnings;

my $file = shift or die "usage: $0 raw.csv\n";
open(my $fh, '<', $file) or die "open $file: $!\n";
my $header = <$fh>;
die "unexpected header\n" unless defined $header && $header =~ /configuration,workload,sample,milliseconds/;
my $has_batch = $header =~ /^batch,/ ? 1 : 0;
my %values;
while (my $line = <$fh>) {
    chomp $line;
    next if $line =~ /^\s*$/;
    my @fields = split(/,/, $line);
    next unless @fields >= ($has_batch ? 5 : 4);
    my ($config, $workload, $sample, $ms) = $has_batch ? @fields[1, 2, 3, 4] : @fields[0, 1, 2, 3];
    push @{$values{"$config\0$workload"}}, 0 + $ms;
}

sub stats {
    my (@v) = sort { $a <=> $b } @_;
    my $n = scalar @v;
    my $median = $n % 2 ? $v[($n - 1) / 2] : ($v[$n / 2 - 1] + $v[$n / 2]) / 2;
    my $p95_index = int(0.95 * $n + 0.999999) - 1;
    $p95_index = 0 if $p95_index < 0;
    $p95_index = $n - 1 if $p95_index >= $n;
    my $p95 = $v[$p95_index];
    my $sum = 0;
    $sum += $_ for @v;
    return ($n, $median, $p95, $sum / $n, $v[0], $v[-1]);
}

print "configuration,workload,count,median_ms,p95_ms,mean_ms,min_ms,max_ms\n";
my @order = qw(R0 R1 R2 R3 P0 O0 H0 T1 T2 X1 X2 D0);
my %known = map { $_ => 1 } @order;
my @configs = (@order, sort grep { !$known{$_} } map { (split /\0/)[0] } keys %values);
my %seen;
for my $config (@configs) {
    next if $seen{$config}++;
    for my $workload (qw(permit deny unavailable)) {
        my $key = "$config\0$workload";
        next unless exists $values{$key};
        my @s = stats(@{$values{$key}});
        printf "%s,%s,%d,%.3f,%.3f,%.3f,%.3f,%.3f\n", $config, $workload, @s;
    }
}
