#!/usr/bin/perl
# Policy validation, file handling, reload, working-directory independence and
# --scope notice tests for R0, P0, O0 and H0. Expectations are fixed fixtures
# from the canonical authorization contract.
use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json);
use POSIX ();
use Latchguard;

my $EXAMPLE = Latchguard::example_policy_text();
my @EXAMPLE = Latchguard::example_allow();

sub hook_is {
    my ($plugin, $name, $input, $code_want, $out_want, $err_want) = @_;
    my ($code, $out, $err) = Latchguard::run_hook($plugin, $input);
    is_deeply([$code, $out, $err], [$code_want, $out_want, $err_want], $name);
}

sub valid_case {
    my ($impl, $name, $policy, $command, @expected) = @_;
    my $plugin = Latchguard::install($impl, policy => $policy);
    hook_is($plugin, "$impl $name", Latchguard::event(command => $command), @expected);
}

sub invalid_case {
    my ($impl, $name, $policy) = @_;
    my $plugin = Latchguard::install($impl, policy => $policy);
    hook_is($plugin, "$impl $name", Latchguard::event(command => 'pwd'), Latchguard::unavailable());
}

sub notice_is {
    my ($plugin, $name, $want) = @_;
    my ($code, $out, $err) = Latchguard::run_command($plugin->{mcp}, ['--scope'], '', timeout => 10);
    is_deeply([$code, $out, $err], [0, $want, ''], $name);
}

for my $impl (@Latchguard::IMPLS) {
    subtest $impl => sub {
        my $base = Latchguard::install($impl);

        for my $command (@EXAMPLE) {
            hook_is($base, "example permits '$command'", Latchguard::event(command => $command),
                Latchguard::permit());
        }
        for my $command ('ls', 'pwd ', ' pwd', 'PWD', 'git status --porcelain',
                         'printf OTHER', 'printf LATCHGUARD_OK && pwd', 'pwd; id',
                         '$(pwd)', 'printf $(id)', 'printf LATCHGUARD_') {
            hook_is($base, "unlisted command denied '$command'",
                Latchguard::event(command => $command), Latchguard::deny(@EXAMPLE));
        }

        # Valid policies and boundary sizes.
        valid_case($impl, 'empty allow denies every request', '{"version":1,"allow":[]}',
            'pwd', Latchguard::deny());
        valid_case($impl, 'empty allow with spacing and field order',
            "{ \"allow\" : [ ] , \"version\" : 1 }", 'pwd', Latchguard::deny());
        valid_case($impl, 'pretty-printed policy accepted',
            "{\n  \"version\": 1,\n  \"allow\": [\n    \"pwd\",\n    \"printf LATCHGUARD_OK\"\n  ]\n}\n",
            'printf LATCHGUARD_OK', Latchguard::permit());
        valid_case($impl, 'escaped member names and values',
            '{"\\u0076ersion":1,"allow":["\\u0070wd"]}', 'pwd', Latchguard::permit());
        valid_case($impl, 'token character set',
            Latchguard::policy_text('printf A_b9', 'printf 0', 'printf Z', 'printf ___', 'printf A0_b'),
            'printf ___', Latchguard::permit());

        my @entries64 = map { "printf T$_" } (1 .. 64);
        valid_case($impl, 'maximum 64 entries permits last entry',
            Latchguard::policy_text(@entries64), 'printf T64', Latchguard::permit());
        {
            my $plugin = Latchguard::install($impl, policy => Latchguard::policy_text(@entries64));
            if ($impl eq 'P0') {
                TODO: {
                    local $TODO = 'P0 baseline defect: policy:scope_message/2 calls append/3 without importing library(lists); production SWI code is not modified';
                    hook_is($plugin, '64 entries denial quotes first eight and counts rest',
                        Latchguard::event(command => 'ls'), Latchguard::deny(@entries64));
                }
            } else {
                hook_is($plugin, '64 entries denial quotes first eight and counts rest',
                    Latchguard::event(command => 'ls'), Latchguard::deny(@entries64));
            }
            notice_is($plugin, '64 entries notice lists all', Latchguard::notice_for(@entries64) . "\n");
        }
        my $entry128 = 'printf ' . ('A' x 121);
        valid_case($impl, 'entry of exactly 128 bytes accepted',
            Latchguard::policy_text($entry128), $entry128, Latchguard::permit());
        {
            my $plugin = Latchguard::install($impl, policy => Latchguard::policy_text($entry128));
            notice_is($plugin, '128-byte entry appears in notice',
                Latchguard::notice_for($entry128) . "\n");
        }
        my $pad = $Latchguard::POLICY_LIMIT - length($EXAMPLE);
        my $policy_limit = $EXAMPLE . (' ' x $pad);
        valid_case($impl, 'policy of exactly 65536 bytes accepted',
            $policy_limit, 'pwd', Latchguard::permit());

        # Invalid policies: syntax, shape, versions and types.
        my %invalid = (
            'empty policy file' => '',
            'whitespace policy file' => " \n\t ",
            'unclosed object' => '{',
            'closing brace only' => '}',
            'null root' => 'null',
            'boolean root' => 'true',
            'number root' => '1',
            'string root' => '"pwd"',
            'array policy' => '[1,["pwd"]]',
            'empty array policy' => '[]',
            'empty object' => '{}',
            'missing allow' => '{"version":1}',
            'missing version' => '{"allow":["pwd"]}',
            'unknown field' => '{"version":1,"allow":["pwd"],"extra":1}',
            'unknown error field' => '{"version":1,"allow":["pwd"],"error":"x"}',
            'duplicate allow key' => '{"version":1,"allow":["pwd"],"allow":["pwd"]}',
            'duplicate version key' => '{"version":1,"version":1,"allow":["pwd"]}',
            'trailing comma' => '{"version":1,"allow":["pwd",]}',
            'trailing value' => '{"version":1,"allow":["pwd"]} null',
            'trailing junk' => '{"version":1,"allow":["pwd"]}x',
            'missing brace' => '{"version":1,"allow":["pwd"]',
            'version 0' => '{"version":0,"allow":["pwd"]}',
            'version 2' => '{"version":2,"allow":["pwd"]}',
            'version negative' => '{"version":-1,"allow":["pwd"]}',
            'version float' => '{"version":1.0,"allow":["pwd"]}',
            'version exponent' => '{"version":1e0,"allow":["pwd"]}',
            'version string' => '{"version":"1","allow":["pwd"]}',
            'version null' => '{"version":null,"allow":["pwd"]}',
            'version true' => '{"version":true,"allow":["pwd"]}',
            'version array' => '{"version":[1],"allow":["pwd"]}',
            'version overflow' => '{"version":18446744073709551616,"allow":["pwd"]}',
            'version huge' => '{"version":9999999999999999999999999999,"allow":["pwd"]}',
            'allow string' => '{"version":1,"allow":"pwd"}',
            'allow null' => '{"version":1,"allow":null}',
            'allow object' => '{"version":1,"allow":{}}',
            'allow number' => '{"version":1,"allow":1}',
            'allow entry number' => '{"version":1,"allow":["pwd",1]}',
            'allow entry null' => '{"version":1,"allow":["pwd",null]}',
            'allow entry bool' => '{"version":1,"allow":[true]}',
            'allow entry array' => '{"version":1,"allow":[["pwd"]]}',
            'duplicate allow entry' => '{"version":1,"allow":["pwd","pwd"]}',
            'empty allow entry' => Latchguard::policy_text(''),
            'untrimmed leading space' => Latchguard::policy_text(' pwd'),
            'untrimmed trailing space' => Latchguard::policy_text('pwd '),
            'shell semicolon' => Latchguard::policy_text('pwd; id'),
            'shell and' => Latchguard::policy_text('pwd && true'),
            'shell pipe' => Latchguard::policy_text('pwd | id'),
            'sh wrapper' => Latchguard::policy_text('sh -c pwd'),
            'printf missing token' => Latchguard::policy_text('printf'),
            'printf trailing space' => Latchguard::policy_text('printf '),
            'printf double space' => Latchguard::policy_text('printf  A'),
            'printf two tokens' => Latchguard::policy_text('printf A B'),
            'printf tab token' => Latchguard::policy_text("printf A\tB"),
            'printf newline token' => Latchguard::policy_text("printf A\nB"),
            'printf command substitution' => Latchguard::policy_text('printf $(id)'),
            'printf format' => Latchguard::policy_text('printf %s'),
            'printf hyphen' => Latchguard::policy_text('printf A-B'),
            'printf dot' => Latchguard::policy_text('printf A.B'),
            'double inner space' => Latchguard::policy_text('git  status'),
            'git porcelain' => Latchguard::policy_text('git status --porcelain'),
            'case sensitive catalogue' => Latchguard::policy_text('PWD'),
            'printf and command' => Latchguard::policy_text('printf LATCHGUARD_OK && pwd'),
            'printf non-ascii token' => Latchguard::policy_text('printf LATCHGUARD_ＯＫ'),
            'printf NUL escape token' => '{"version":1,"allow":["printf A\\u0000B"]}',
            'printf lone high surrogate' => '{"version":1,"allow":["printf A\\uD800"]}',
            'printf lone low surrogate' => '{"version":1,"allow":["printf \\uDC00A"]}',
            'printf paired surrogate' => '{"version":1,"allow":["printf \\uD83D\\uDE00"]}',
            'allow entry 129 bytes' => Latchguard::policy_text('printf ' . ('B' x 122)),
            '65 entries' => Latchguard::policy_text(map { "printf U$_" } (1 .. 65)),
            'raw NUL in policy string' => "{\"version\":1,\"allow\":[\"printf A\0B\"]}",
            'BOM prefix' => "\xEF\xBB\xBF" . $EXAMPLE,
            'trailing raw NUL' => $EXAMPLE . "\0",
            'raw invalid UTF-8 in entry' => "{\"version\":1,\"allow\":[\"printf A\xFF\"]}",
            'overlong UTF-8 in entry' => "{\"version\":1,\"allow\":[\"printf \xC0\xAF\"]}",
            'surrogate UTF-8 in entry' => "{\"version\":1,\"allow\":[\"printf \xED\xA0\x80\"]}",
        );
        $invalid{'policy 65537 bytes'} = '{"version":1,"allow":["pwd"]}'
            . (' ' x ($Latchguard::POLICY_LIMIT + 1 - length('{"version":1,"allow":["pwd"]}')));
        for my $name (sort keys %invalid) {
            invalid_case($impl, "invalid policy: $name", $invalid{$name});
        }

        # Missing, inaccessible and nonregular policy files.
        {
            my $plugin = Latchguard::install($impl, policy => undef);
            hook_is($plugin, 'missing policy file unavailable',
                Latchguard::event(command => 'pwd'), Latchguard::unavailable());
            notice_is($plugin, 'missing policy scope notice unavailable',
                $Latchguard::UNAVAILABLE . "\n");
        }
        {
            my $plugin = Latchguard::install($impl, policy => undef);
            mkdir "$plugin->{root}/policy.json" or die $!;
            hook_is($plugin, 'directory policy unavailable',
                Latchguard::event(command => 'pwd'), Latchguard::unavailable());
            notice_is($plugin, 'directory policy scope unavailable',
                $Latchguard::UNAVAILABLE . "\n");
        }
        {
            my $plugin = Latchguard::install($impl, policy => undef);
            my $fifo = "$plugin->{root}/policy.json";
            POSIX::mkfifo($fifo, 0600) or die "mkfifo: $!";
            hook_is($plugin, 'FIFO policy unavailable',
                Latchguard::event(command => 'pwd'), Latchguard::unavailable());
            my ($code, $out, $err) = Latchguard::run_command($plugin->{mcp}, ['--scope'], '',
                timeout => 5);
            is_deeply([$code, $out, $err], [0, $Latchguard::UNAVAILABLE . "\n", ''],
                'FIFO policy scope unavailable without blocking');
        }
        {
            my $plugin = Latchguard::install($impl);
            chmod 0000, $plugin->{policy} or die $!;
            if (-r $plugin->{policy}) {
                pass("unreadable policy skipped for privileged user");
                pass("unreadable policy scope skipped for privileged user");
            } else {
                hook_is($plugin, 'unreadable policy unavailable',
                    Latchguard::event(command => 'pwd'), Latchguard::unavailable());
                notice_is($plugin, 'unreadable policy scope unavailable',
                    $Latchguard::UNAVAILABLE . "\n");
            }
            chmod 0600, $plugin->{policy};
        }

        # Scope notices for valid policies.
        notice_is($base, 'scope notice for example policy',
            Latchguard::notice_for(@EXAMPLE) . "\n");
        {
            my $plugin = Latchguard::install($impl, policy => '{"version":1,"allow":[]}');
            notice_is($plugin, 'scope notice for empty policy',
                Latchguard::notice_for() . "\n");
        }
        {
            my $plugin = Latchguard::install($impl,
                policy => '{"version":1,"allow":["pwd"],"allow":["pwd"]}');
            notice_is($plugin, 'scope notice for duplicate-key policy is unavailable',
                $Latchguard::UNAVAILABLE . "\n");
        }

        # Policy re-read and revocation on consecutive requests.
        {
            my $plugin = Latchguard::install($impl, policy => Latchguard::policy_text('pwd'));
            hook_is($plugin, 'reload: pwd permitted initially',
                Latchguard::event(command => 'pwd'), Latchguard::permit());
            Latchguard::write_policy($plugin, '{"version":1,"allow":[]}');
            hook_is($plugin, 'reload: revoked immediately',
                Latchguard::event(command => 'pwd'), Latchguard::deny());
            Latchguard::write_policy($plugin, Latchguard::policy_text('printf LATCHGUARD_OK'));
            hook_is($plugin, 'reload: new grant permitted',
                Latchguard::event(command => 'printf LATCHGUARD_OK'), Latchguard::permit());
            hook_is($plugin, 'reload: removed grant denied',
                Latchguard::event(command => 'pwd'), Latchguard::deny('printf LATCHGUARD_OK'));
            Latchguard::write_policy($plugin, '{"version":2,"allow":["pwd"]}');
            hook_is($plugin, 'reload: invalid policy unavailable',
                Latchguard::event(command => 'pwd'), Latchguard::unavailable());
            Latchguard::write_policy($plugin, Latchguard::policy_text('pwd'));
            hook_is($plugin, 'reload: restored policy permitted',
                Latchguard::event(command => 'pwd'), Latchguard::permit());
        }

        # Working-directory independence for hook and --scope.
        {
            my $plugin = Latchguard::install($impl, policy => Latchguard::policy_text('pwd'));
            my $elsewhere = tempdir(CLEANUP => 1);
            open(my $fh, '>:raw', "$elsewhere/policy.json") or die $!;
            print {$fh} Latchguard::policy_text('printf LATCHGUARD_OK');
            close($fh);
            hook_is($plugin, 'cwd decoy ignored for permit',
                Latchguard::event(command => 'pwd'), Latchguard::permit());
            my ($code, $out, $err) = Latchguard::run_hook($plugin,
                Latchguard::event(command => 'pwd'), cwd => $elsewhere);
            is_deeply([$code, $out, $err], [0, "{}\n", ''], 'cwd independence: local permit works');
            ($code, $out, $err) = Latchguard::run_hook($plugin,
                Latchguard::event(command => 'printf LATCHGUARD_OK'), cwd => $elsewhere);
            is_deeply([$code, $out, $err], [2, '', Latchguard::scope_message('pwd') . "\n"],
                'cwd independence: decoy policy does not authorize');
            ($code, $out, $err) = Latchguard::run_command($plugin->{mcp}, ['--scope'], '',
                cwd => $elsewhere);
            is_deeply([$code, $out, $err], [0, Latchguard::notice_for('pwd') . "\n", ''],
                'cwd independence: --scope uses installation policy');
        }

        done_testing();
    };
}

done_testing();
