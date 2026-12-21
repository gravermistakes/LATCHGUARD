use strict;
use warnings;
use FindBin;
use Cwd qw(abs_path);
use IPC::Open3;
use Symbol qw(gensym);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
my $root=abs_path("$FindBin::Bin/../../..");
print "batch,configuration,workload,sample,milliseconds\n";
# Configurations: R0, R1 and P0 are the existing controls; O0 and H0 are the
# native Odin and Haskell implementations built with -o:speed and ghc -O2.
# Each root must contain policy.json with the unchanged example policy.
for my $batch (1..3) {
 for my $sample (1..($ENV{TREEHALLA_SAMPLES} || 1000)) {
  my @configs=([R0=>'latchguard','target/debug'],[R1=>'latchguard','target/release'],[P0=>'latchguard-swipl','bin'],[O0=>'research/treehalla/odin','bin'],[H0=>'research/treehalla/controls/haskell','bin']);
  @configs=reverse @configs if $sample%2;
  for my $c (@configs) {
   for my $work ('permit','deny','unavailable') {
    local $ENV{CLAUDE_PLUGIN_ROOT}="$root/$c->[1]";
    my $input=$work eq 'unavailable' ? '{' : '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"'.($work eq 'permit'?'pwd':'ls').'"}}';
    my $err=gensym;
    my $start=clock_gettime(CLOCK_MONOTONIC);
    my $pid=open3(my $in,my $out,$err,"$root/$c->[1]/$c->[2]/latchguard-hook");
    print $in $input; close $in;
    my $stdout=join('',<$out>); my $stderr=join('',<$err>);
    waitpid($pid,0); my $status=$?;
    my $elapsed=1000*(clock_gettime(CLOCK_MONOTONIC)-$start);
    die "Unexpected result $c->[0] $work" unless $status==($work eq 'permit'?0:512) && ($work eq 'permit' ? $stdout eq "{}\n" && $stderr eq '' : $stdout eq '' && $stderr =~ /^LATCHGUARD:/);
    print "$batch,$c->[0],$work,$sample,$elapsed\n";
   }
  }
 }
}
