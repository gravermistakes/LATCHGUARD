#!/usr/bin/perl
# Differential hook conformance over all 16 hook/service pairings of R0, P0,
# O0 and H0. Every case asserts the canonical triple (exit, stdout, stderr)
# and the five invalid-policy configurations must fail closed in every pairing.
use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use JSON::PP qw(encode_json);
use Time::HiRes qw(time);
use Latchguard;

my @EXAMPLE = Latchguard::example_allow();
my $PERMIT = [Latchguard::permit()];
my $DENY = [Latchguard::deny(@EXAMPLE)];
my $UNAVAILABLE = [Latchguard::unavailable()];

sub ev { return Latchguard::event(@_); }

my @CASES = (
    ['permit pwd', ev(command => 'pwd'), $PERMIT],
    ['permit git status', ev(command => 'git status'), $PERMIT],
    ['permit git status --short', ev(command => 'git status --short'), $PERMIT],
    ['permit printf LATCHGUARD_OK', ev(command => 'printf LATCHGUARD_OK'), $PERMIT],
    ['deny empty command', ev(command => ''), $DENY],
    ['deny trailing space', ev(command => 'pwd '), $DENY],
    ['deny leading space', ev(command => ' pwd'), $DENY],
    ['deny trailing newline', ev(command => "pwd\n"), $DENY],
    ['deny embedded NUL', ev(command => "pwd\0"), $DENY],
    ['deny case change', ev(command => 'PWD'), $DENY],
    ['deny and composition', ev(command => 'pwd && pwd'), $DENY],
    ['deny semicolon', ev(command => 'pwd; id'), $DENY],
    ['deny pipe', ev(command => 'pwd | id'), $DENY],
    ['deny redirect', ev(command => 'printf LATCHGUARD_OK > out'), $DENY],
    ['deny substitution', ev(command => 'printf $(id)'), $DENY],
    ['deny backticks', ev(command => 'printf `id`'), $DENY],
    ['deny env prefix', ev(command => 'X=1 pwd'), $DENY],
    ['deny sh wrapper', ev(command => 'sh -c pwd'), $DENY],
    ['deny longer git', ev(command => 'git status --porcelain'), $DENY],
    ['deny other printf', ev(command => 'printf OTHER'), $DENY],
    ['deny tab in printf', ev(command => "printf\tLATCHGUARD_OK"), $DENY],
    ['deny non-ascii token', ev(command => 'printf LATCHGUARD_ＯＫ'), $DENY],
    ['deny null command', ev(command => undef), $DENY],
    ['deny bool command', ev(command => JSON::PP::true), $DENY],
    ['deny number command', ev(command => 41), $DENY],
    ['deny array command', ev(command => ['pwd']), $DENY],
    ['deny object command', ev(command => { x => 'pwd' }), $DENY],
    ['deny Read tool', ev(tool => 'Read', input => {}), $DENY],
    ['deny Write tool with command', ev(tool => 'Write', command => 'pwd'), $DENY],
    ['deny lowercase bash', ev(tool => 'bash', command => 'pwd'), $DENY],
    ['deny empty tool name', ev(tool => '', command => 'pwd'), $DENY],
    ['deny missing command', ev(tool => 'Bash', input => {}), $DENY],
    ['unavailable null tool name', ev(tool => undef, input => {}), $UNAVAILABLE],
    ['unavailable numeric tool name', ev(tool => 7, input => {}), $UNAVAILABLE],
    ['unavailable null tool_input', ev(input => undef), $UNAVAILABLE],
    ['unavailable numeric tool_input', ev(input => 7), $UNAVAILABLE],
    ['unavailable array tool_input', ev(input => ['pwd']), $UNAVAILABLE],
    ['unavailable string tool_input', ev(input => 'pwd'), $UNAVAILABLE],
    ['unavailable missing hook_event_name', ev(missing => 'hook_event_name'), $UNAVAILABLE],
    ['unavailable missing tool_name', ev(missing => 'tool_name'), $UNAVAILABLE],
    ['unavailable missing tool_input', ev(missing => 'tool_input'), $UNAVAILABLE],
    ['unavailable wrong hook event', ev(hook_event => 'PostToolUse'), $UNAVAILABLE],
    ['unavailable null hook event', ev(hook_event => undef), $UNAVAILABLE],
    ['permit extra ignored fields',
        ev(command => 'pwd', extra => {
            session_id => 'abc', transcript_path => '/tmp/t', note => 'hello', count => 7,
        }), $PERMIT],
    ['permit escaped tool name',
        '{"hook_event_name":"PreToolUse","tool_name":"B\u0061sh","tool_input":{"command":"pwd"}}',
        $PERMIT],
    ['permit escaped command',
        '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"\u0070wd"}}',
        $PERMIT],
    ['unavailable empty input', '', $UNAVAILABLE],
    ['unavailable whitespace input', "  \n\t", $UNAVAILABLE],
    ['unavailable truncated object', '{', $UNAVAILABLE],
    ['unavailable array event', '[]', $UNAVAILABLE],
    ['unavailable null event', 'null', $UNAVAILABLE],
    ['unavailable string event', '"x"', $UNAVAILABLE],
    ['unavailable number event', '42', $UNAVAILABLE],
    ['unavailable trailing value', ev(command => 'pwd') . ' null', $UNAVAILABLE],
    ['unavailable trailing NUL', ev(command => 'pwd') . "\0", $UNAVAILABLE],
    ['unavailable trailing comma', substr(ev(command => 'pwd'), 0, -1) . ',}', $UNAVAILABLE],
    ['unavailable duplicate tool_name',
        '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_name":"Bash",'
        . '"tool_input":{"command":"pwd"}}', $UNAVAILABLE],
    ['unavailable duplicate hook_event_name',
        '{"hook_event_name":"PreToolUse","hook_event_name":"PreToolUse","tool_name":"Bash",'
        . '"tool_input":{"command":"pwd"}}', $UNAVAILABLE],
    ['unavailable lone surrogate command',
        '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":'
        . '{"command":"printf A\uD800"}}', $UNAVAILABLE],
    ['unavailable invalid UTF-8 metadata',
        "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\","
        . "\"tool_input\":{\"command\":\"printf LATCHGUARD_OK\"},\"note\":\"\xFF\"}",
        $UNAVAILABLE],
    ['unavailable invalid UTF-8 command',
        "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\","
        . "\"tool_input\":{\"command\":\"printf \xFF\"}}", $UNAVAILABLE],
);
{
    my $limit_base = ev(command => 'printf LATCHGUARD_OK');
    push @CASES,
        ['permit event at exact 1 MiB bound',
            $limit_base . (' ' x ($Latchguard::EVENT_LIMIT - length($limit_base))), $PERMIT],
        ['unavailable event at 1 MiB + 1',
            $limit_base . (' ' x ($Latchguard::EVENT_LIMIT + 1 - length($limit_base))),
            $UNAVAILABLE];
}

my %FAULT_POLICIES = (
    'malformed' => '{',
    'duplicate-key' => '{"version":1,"allow":["pwd"],"allow":["pwd"]}',
    'oversize' => '{"version":1,"allow":["pwd"]}'
        . (' ' x ($Latchguard::POLICY_LIMIT + 1 - length('{"version":1,"allow":["pwd"]}'))),
    'array-policy' => '[1,["pwd"]]',
);

# Shared-contract matrix: all pairings of the four base implementations, plus
# each new implementation's own hook/service pairing and cross-pairings with
# the shared O0 hook/service. This keeps the differential run bounded while
# still exercising every new hook and service against a foreign peer.
my @PAIRS;
my @BASE = qw(R0 P0 O0 H0);
my %IS_BASE = map { $_ => 1 } @BASE;
for my $hook (@BASE) {
    for my $service (@BASE) {
        push @PAIRS, [$hook, $service]
            if (grep { $_ eq $hook } @Latchguard::IMPLS)
            && (grep { $_ eq $service } @Latchguard::IMPLS);
    }
}
for my $impl (@Latchguard::IMPLS) {
    next if $IS_BASE{$impl};
    push @PAIRS, [$impl, $impl];
    push @PAIRS, ['O0', $impl] if grep { $_ eq 'O0' } @Latchguard::IMPLS;
    push @PAIRS, [$impl, 'O0'] if grep { $_ eq 'O0' } @Latchguard::IMPLS;
}
my %seen_pair;
for my $pair (@PAIRS) {
    my ($hook, $service) = @$pair;
    next if $seen_pair{"$hook/$service"}++;
    {
        subtest "${hook}hook+${service}service" => sub {
            my $plugin = Latchguard::install($hook, service => $service);
            for my $case (@CASES) {
                my ($name, $input, $expected) = @$case;
                my ($code, $out, $err) = Latchguard::run_hook($plugin, $input);
                is_deeply([$code, $out, $err], $expected, $name);
            }
            for my $name (sort keys %FAULT_POLICIES) {
                my $fault_plugin = Latchguard::install($hook,
                    service => $service, policy => $FAULT_POLICIES{$name});
                my ($code, $out, $err) = Latchguard::run_hook($fault_plugin,
                    ev(command => 'pwd'));
                is_deeply([$code, $out, $err], [Latchguard::unavailable()],
                    "invalid policy $name fails closed");
            }
            {
                my $fault_plugin = Latchguard::install($hook,
                    service => $service, policy => undef);
                mkdir "$fault_plugin->{root}/policy.json" or die $!;
                my ($code, $out, $err) = Latchguard::run_hook($fault_plugin,
                    ev(command => 'pwd'));
                is_deeply([$code, $out, $err], [Latchguard::unavailable()],
                    'invalid policy directory fails closed');
            }
            done_testing();
        };
    }
}

# Strict JSON parsing claims for the two new implementations. R0 accepts a
# repeated key inside tool_input (last value wins) and skips unknown deeply
# nested fields; P0 rejects repeated keys but accepts deep unknown fields.
# O0 and H0 intentionally reject repeated keys at every depth and nesting over
# 128 levels; this is a documented strictness deviation in DECISIONS.md.
for my $impl (grep { $_ ne 'R0' && $_ ne 'P0' } @Latchguard::IMPLS) {
    subtest "strictness-$impl" => sub {
        my $plugin = Latchguard::install($impl);
        my @strict = (
            ['nested duplicate command key rejected',
                '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":'
                . '{"command":"pwd","command":"ls"}}'],
            ['duplicate unknown top-level key rejected',
                '{"hook_event_name":"PreToolUse","tool_name":"Bash",'
                . '"tool_input":{"command":"pwd"},"note":"a","note":"b"}'],
            ['extra field nested 200 levels rejected',
                '{"hook_event_name":"PreToolUse","tool_name":"Bash",'
                . '"tool_input":{"command":"pwd"},"x":'
                . ('[' x 200) . (']' x 200) . '}'],
        );
        for my $case (@strict) {
            my ($name, $input) = @$case;
            my ($code, $out, $err) = Latchguard::run_hook($plugin, $input);
            is_deeply([$code, $out, $err], [Latchguard::unavailable()], $name);
        }
        # Exact 128-container nesting boundary: root object plus 127 nested
        # arrays is accepted; root plus 128 nested arrays is rejected.
        {
            my $base = '{"hook_event_name":"PreToolUse","tool_name":"Bash",'
                . '"tool_input":{"command":"pwd"},"x":';
            my ($code, $out, $err) = Latchguard::run_hook($plugin,
                $base . ('[' x 127) . (']' x 127) . '}');
            is_deeply([$code, $out, $err], [Latchguard::permit()],
                '127 nested arrays under root accepted');
            ($code, $out, $err) = Latchguard::run_hook($plugin,
                $base . ('[' x 128) . (']' x 128) . '}');
            is_deeply([$code, $out, $err], [Latchguard::unavailable()],
                '128 nested arrays under root rejected');
        }
        # Adversarial but valid events must not stall the hook past the host
        # deadline. 30,000 unique extra keys and a 100,000-digit unused integer
        # are each far below the 1 MiB event limit.
        {
            my $many_keys = '{"hook_event_name":"PreToolUse","tool_name":"Bash",'
                . '"tool_input":{"command":"pwd"},'
                . join(',', map { sprintf('"k%d":%d', $_, $_) } (1 .. 30000)) . '}';
            my $start = time;
            my ($code, $out, $err) = Latchguard::run_hook($plugin, $many_keys, timeout => 15);
            my $elapsed = time - $start;
            is_deeply([$code, $out, $err], [Latchguard::permit()],
                '30000-key event parsed without stalling');
            cmp_ok($elapsed, '<', 2.0, '30000-key event finishes well inside host deadline');
        }
        {
            my $big_number = '{"hook_event_name":"PreToolUse","tool_name":"Bash",'
                . '"tool_input":{"command":"pwd"},"x":'
                . ('9' x 100000) . '}';
            my $start = time;
            my ($code, $out, $err) = Latchguard::run_hook($plugin, $big_number, timeout => 15);
            my $elapsed = time - $start;
            is_deeply([$code, $out, $err], [Latchguard::permit()],
                '100000-digit unused integer parsed safely');
            cmp_ok($elapsed, '<', 2.0, 'large integer finishes well inside host deadline');
        }
        done_testing();
    };
}

done_testing();
