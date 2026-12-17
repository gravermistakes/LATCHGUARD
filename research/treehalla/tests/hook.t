use strict;
use warnings;
use FindBin;
use Cwd qw(abs_path);
use IPC::Open3;
use Symbol qw(gensym);
use JSON::PP;
use Test::More;
use File::Temp qw(tempdir);

my $repo = abs_path("$FindBin::Bin/../../..");
my $cwd = tempdir(CLEANUP => 1);
chdir $cwd or die $!;
my @allowed = ('pwd','git status','git status --short','printf LATCHGUARD_OK');
my $scope = 'LATCHGUARD: outside authorized scope. Permitted: '.join(', ', @allowed).".\n";
my $failure = "LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized.\n";
sub event {
    return encode_json({hook_event_name=>'PreToolUse',tool_name=>'Bash',tool_input=>{command=>shift}});
}
my @cases = (
    (map { [$_,event($_),[0,"{}\n",'']] } @allowed),
    (map { [$_,event($_),[2,'',$scope]] } ('ls','pwd ','printf OTHER','git status -s')),
    ['truncated','{',[2,'',$failure]],
);
for my $config (['R0','latchguard','target/debug'],['P0','latchguard-swipl','bin']) {
    my ($id,$dir,$bin) = @$config;
    local $ENV{CLAUDE_PLUGIN_ROOT} = "$repo/$dir";
    for my $case (@cases) {
        my ($name,$input,$expected) = @$case;
        my $err = gensym;
        my $pid = open3(my $in,my $out,$err,"$repo/$dir/$bin/latchguard-hook");
        print $in $input;
        close $in;
        my ($stdout,$stderr) = (join('',<$out>),join('',<$err>));
        waitpid($pid,0);
        is_deeply([$?,$stdout,$stderr],[$expected->[0]<<8,@$expected[1,2]],"$id [$name]");
    }
}
chdir $repo or die $!;
done_testing;
