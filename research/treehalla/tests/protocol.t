#!/usr/bin/perl
# Private stdio MCP protocol tests for R0, P0, O0 and H0: initialization and
# version negotiation, tools/list, tools/call decisions, malformed input,
# fail-closed policy errors, reload, RPC line bounds and absence of execution.
use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json decode_json);
use Latchguard;

my @EXAMPLE = Latchguard::example_allow();
my @VERSIONS = qw(2024-11-05 2025-03-26 2025-06-18 2025-11-25);
my $RPC_LINE_LIMIT = 2 * 1024 * 1024;

sub expected_schema {
    return {
        '$schema' => 'https://json-schema.org/draft/2020-12/schema',
        type => 'object',
        properties => {
            tool_name => { default => undef },
            command => { default => undef },
        },
    };
}

sub expected_deny_object {
    my (@allow) = @_;
    return {
        hookSpecificOutput => {
            hookEventName => 'PreToolUse',
            permissionDecision => 'deny',
            permissionDecisionReason => Latchguard::scope_message(@allow),
        },
    };
}

sub check_envelope {
    my ($reply, $id, $name) = @_;
    is(ref($reply), 'HASH', "$name: reply is object");
    return 0 unless ref($reply) eq 'HASH';
    is($reply->{jsonrpc}, '2.0', "$name: jsonrpc 2.0");
    is($reply->{id}, $id, "$name: matching id");
    return 1;
}

sub expect_permit {
    my ($reply, $id, $name) = @_;
    return unless check_envelope($reply, $id, $name);
    ok(!exists $reply->{error}, "$name: no error");
    is(Latchguard::result_text($reply), '{}', "$name: permit text is {}");
    ok(exists $reply->{result} && ref($reply->{result}) eq 'HASH'
        && exists $reply->{result}{isError} && !$reply->{result}{isError},
        "$name: isError false");
}

sub expect_deny {
    my ($reply, $id, $name, @allow) = @_;
    return unless check_envelope($reply, $id, $name);
    ok(!exists $reply->{error}, "$name: no error");
    my $text = Latchguard::result_text($reply);
    my $decoded = defined $text ? eval { decode_json($text) } : undef;
    is_deeply($decoded, expected_deny_object(@allow), "$name: denial JSON payload");
    ok(exists $reply->{result} && ref($reply->{result}) eq 'HASH'
        && exists $reply->{result}{isError} && !$reply->{result}{isError},
        "$name: isError false");
}

sub expect_error {
    my ($reply, $id, $name, $code) = @_;
    return unless check_envelope($reply, $id, $name);
    ok(!exists $reply->{result}, "$name: no result");
    is(ref($reply->{error}), 'HASH', "$name: error object");
    is($reply->{error}{code}, $code, "$name: error code $code") if ref($reply->{error}) eq 'HASH';
}

for my $impl (@Latchguard::IMPLS) {
    subtest $impl => sub {
        my $plugin = Latchguard::install($impl);

        for my $version (@VERSIONS) {
            my $session = Latchguard::mcp_start($plugin->{mcp});
            my $reply = Latchguard::mcp_initialize($session, $version);
            is(ref($reply), 'HASH', "initialize $version reply");
            next unless ref($reply) eq 'HASH';
            is($reply->{id}, 0, "initialize $version id");
            is($reply->{jsonrpc}, '2.0', "initialize $version envelope");
            is($reply->{result}{protocolVersion}, $version, "initialize $version echoes supported version");
            is_deeply($reply->{result}{capabilities}{tools}, {}, "initialize $version tools capability");
            ok(ref($reply->{result}{serverInfo}) eq 'HASH'
                && length($reply->{result}{serverInfo}{name} // '') > 0
                && length($reply->{result}{serverInfo}{version} // '') > 0,
                "initialize $version serverInfo name and version");
            my ($exited) = Latchguard::mcp_close($session);
            ok($exited, "service $version exits on stdin EOF");
        }
        {
            my $session = Latchguard::mcp_start($plugin->{mcp});
            my $reply = Latchguard::mcp_initialize($session, '1999-01-01');
            is($reply->{result}{protocolVersion}, '2025-11-25', 'unknown protocol version falls back to 2025-11-25');
            Latchguard::mcp_close($session);
        }

        # Persistent service session covering the full private protocol.
        my $session = Latchguard::mcp_start($plugin->{mcp});
        Latchguard::mcp_initialize($session);

        my $list = Latchguard::mcp_request($session,
            { jsonrpc => '2.0', id => 1, method => 'tools/list' });
        check_envelope($list, 1, 'tools/list');
        my $tools = $list->{result}{tools};
        is(ref($tools), 'ARRAY', 'tools/list returns tools array');
        is(scalar(@$tools), 1, 'tools/list exposes exactly one tool') if ref($tools) eq 'ARRAY';
        if (ref($tools) eq 'ARRAY' && @$tools == 1) {
            is($tools->[0]{name}, 'authorize', 'tool name is authorize');
            ok(length($tools->[0]{description} // '') > 0, 'tool has a description');
            is_deeply($tools->[0]{inputSchema}, expected_schema(), 'tool input schema matches contract');
        }

        my $ping = Latchguard::mcp_request($session, { jsonrpc => '2.0', id => 2, method => 'ping' });
        check_envelope($ping, 2, 'ping');
        is_deeply($ping->{result}, {}, 'ping returns empty result');

        expect_permit(Latchguard::mcp_call($session, 3,
            { tool_name => 'Bash', command => 'printf LATCHGUARD_OK' }), 3, 'call permitted command');
        expect_permit(Latchguard::mcp_call($session, 4,
            { tool_name => 'Bash', command => 'pwd', description => 'ignored', extra => 1 }),
            4, 'call ignores extra argument fields');

        expect_deny(Latchguard::mcp_call($session, 5,
            { tool_name => 'Bash', command => 'ls' }), 5, 'call unlisted command', @EXAMPLE);
        expect_deny(Latchguard::mcp_call($session, 6,
            { tool_name => 'Read' }), 6, 'call non-Bash tool', @EXAMPLE);
        expect_deny(Latchguard::mcp_call($session, 7,
            { tool_name => 'Bash', command => 41 }), 7, 'call non-string command', @EXAMPLE);
        expect_deny(Latchguard::mcp_call($session, 8,
            { tool_name => 'Bash', command => ['pwd'] }), 8, 'call array command', @EXAMPLE);
        expect_deny(Latchguard::mcp_call($session, 9,
            { tool_name => 5, command => 'pwd' }), 9, 'call non-string tool name', @EXAMPLE);
        expect_deny(Latchguard::mcp_call($session, 10,
            { tool_name => 'Bash', command => 'pwd && true' }), 10, 'call composed command', @EXAMPLE);

        # Missing or null arguments deny; no tool execution side effect occurs.
        my $missing_args = Latchguard::mcp_request($session,
            { jsonrpc => '2.0', id => 11, method => 'tools/call', params => { name => 'authorize' } });
        expect_deny($missing_args, 11, 'call with missing arguments', @EXAMPLE);
        my $null_args = Latchguard::mcp_request($session,
            { jsonrpc => '2.0', id => 12, method => 'tools/call',
              params => { name => 'authorize', arguments => undef } });
        expect_deny($null_args, 12, 'call with null arguments', @EXAMPLE);
        my $marker = "$plugin->{root}/must-not-exist";
        expect_deny(Latchguard::mcp_call($session, 13,
            { tool_name => 'Bash', command => "touch $marker" }), 13,
            'call shell command denied', @EXAMPLE);
        ok(!-e $marker, 'service did not execute the denied command');

        # Notifications produce no reply; the next response still matches its id.
        Latchguard::mcp_send($session,
            { jsonrpc => '2.0', method => 'notifications/cancelled', params => { requestId => 999 } });
        expect_permit(Latchguard::mcp_call($session, 14,
            { tool_name => 'Bash', command => 'pwd' }), 14,
            'call after notification still answered in order');

        expect_error(Latchguard::mcp_request($session,
            { jsonrpc => '2.0', id => 15, method => 'tools/call', params => { name => 'unknown' } }),
            15, 'unknown tool', -32602);
        expect_error(Latchguard::mcp_request($session,
            { jsonrpc => '2.0', id => 16, method => 'unknown/method' }),
            16, 'unknown method', -32601);

        my ($exited) = Latchguard::mcp_close($session);
        ok($exited, 'persistent service exits on stdin EOF');

        # Policy re-read and revocation inside one persistent connection.
        {
            my $reload = Latchguard::install($impl, policy => Latchguard::policy_text('pwd'));
            my $reload_session = Latchguard::mcp_start($reload->{mcp});
            Latchguard::mcp_initialize($reload_session);
            expect_permit(Latchguard::mcp_call($reload_session, 20,
                { tool_name => 'Bash', command => 'pwd' }), 20, 'reload: initial permit');
            Latchguard::write_policy($reload, '{"version":1,"allow":[]}');
            expect_deny(Latchguard::mcp_call($reload_session, 21,
                { tool_name => 'Bash', command => 'pwd' }), 21, 'reload: revocation denied');
            Latchguard::write_policy($reload,
                Latchguard::policy_text('pwd', 'printf LATCHGUARD_OK'));
            expect_permit(Latchguard::mcp_call($reload_session, 22,
                { tool_name => 'Bash', command => 'printf LATCHGUARD_OK' }), 22,
                'reload: expanded grant permitted');
            Latchguard::write_policy($reload, '{');
            expect_error(Latchguard::mcp_call($reload_session, 23,
                { tool_name => 'Bash', command => 'pwd' }), 23,
                'reload: invalid policy is unavailable', -32603);
            my $bad_plugin = Latchguard::install($impl, policy => '{');
            my $bad_session = Latchguard::mcp_start($bad_plugin->{mcp});
            Latchguard::mcp_initialize($bad_session);
            my $bad_reply = Latchguard::mcp_call($bad_session, 24,
                { tool_name => 'Bash', command => 'pwd' });
            check_envelope($bad_reply, 24, 'malformed policy call');
            ok(ref($bad_reply->{error}) eq 'HASH'
                && $bad_reply->{error}{code} == -32603
                && ($bad_reply->{error}{message} // '') =~ /authorization unavailable/i,
                'malformed policy error is -32603 authorization unavailable');
            Latchguard::mcp_close($bad_session);
            Latchguard::write_policy($reload, Latchguard::policy_text('pwd'));
            expect_permit(Latchguard::mcp_call($reload_session, 25,
                { tool_name => 'Bash', command => 'pwd' }), 25,
                'reload: service recovers after invalid policy');
            Latchguard::mcp_close($reload_session);
        }

        # Fail-closed invalid policy configurations.
        my %invalid = (
            'malformed policy' => '{',
            'duplicate-key policy' => '{"version":1,"allow":["pwd"],"allow":["pwd"]}',
            'oversize policy' => '{"version":1,"allow":["pwd"]}'
                . (' ' x ($Latchguard::POLICY_LIMIT + 1 - length('{"version":1,"allow":["pwd"]}'))),
            'array policy' => '[]',
            'missing policy' => undef,
        );
        for my $name (sort keys %invalid) {
            my $bad_plugin = Latchguard::install($impl, policy => $invalid{$name});
            my $bad_session = Latchguard::mcp_start($bad_plugin->{mcp});
            Latchguard::mcp_initialize($bad_session);
            my $reply = Latchguard::mcp_call($bad_session, 30,
                { tool_name => 'Bash', command => 'pwd' });
            check_envelope($reply, 30, "$name call");
            ok(!exists $reply->{result}, "$name call has no result");
            ok(ref($reply->{error}) eq 'HASH' && $reply->{error}{code} == -32603
                && ($reply->{error}{message} // '') =~ /authorization unavailable/i,
                "$name call is -32603 authorization unavailable");
            Latchguard::mcp_close($bad_session);
        }
        {
            my $bad_plugin = Latchguard::install($impl, policy => undef);
            mkdir "$bad_plugin->{root}/policy.json" or die $!;
            my $bad_session = Latchguard::mcp_start($bad_plugin->{mcp});
            Latchguard::mcp_initialize($bad_session);
            my $reply = Latchguard::mcp_call($bad_session, 31,
                { tool_name => 'Bash', command => 'pwd' });
            check_envelope($reply, 31, 'directory policy call');
            ok(!exists $reply->{result} && ref($reply->{error}) eq 'HASH'
                && $reply->{error}{code} == -32603,
                'directory policy call is -32603 unavailable');
            Latchguard::mcp_close($bad_session);
        }

        # Malformed frames and requests before initialization never authorize.
        {
            my $s = Latchguard::mcp_start($plugin->{mcp});
            Latchguard::mcp_initialize($s);
            Latchguard::mcp_send_raw($s, '{bad-json');
            my @lines = Latchguard::mcp_drain($s, 0.5);
            my @results = grep { /"result"\s*:/ } @lines;
            is(scalar(@results), 0, 'malformed frame produces no result');
            Latchguard::mcp_close($s);
        }
        {
            my $s = Latchguard::mcp_start($plugin->{mcp});
            Latchguard::mcp_initialize($s);
            Latchguard::mcp_send_raw($s, '[]');
            my @lines = Latchguard::mcp_drain($s, 0.5);
            my @results = grep { /"result"\s*:/ } @lines;
            is(scalar(@results), 0, 'non-object JSON-RPC frame produces no result');
            Latchguard::mcp_close($s);
        }
        {
            my $s = Latchguard::mcp_start($plugin->{mcp});
            Latchguard::mcp_send_raw($s, '{bad-json');
            my @lines = Latchguard::mcp_drain($s, 0.5);
            my @results = grep { /"result"\s*:/ } @lines;
            is(scalar(@results), 0, 'malformed frame before initialize produces no result');
            Latchguard::mcp_close($s);
        }
        {
            my $s = Latchguard::mcp_start($plugin->{mcp});
            Latchguard::mcp_send($s,
                { jsonrpc => '2.0', id => 1, method => 'tools/list' });
            my @lines = Latchguard::mcp_drain($s, 0.5);
            my @results = grep { /"result"\s*:/ } @lines;
            is(scalar(@results), 0, 'request before initialize produces no result');
            Latchguard::mcp_close($s);
        }

        # Candidate-specific RPC line bound: exactly 2 MiB accepted, one more rejected.
        if ($impl ne 'R0' && $impl ne 'P0') {
            my $bounded = Latchguard::mcp_start($plugin->{mcp});
            Latchguard::mcp_initialize($bounded);
            my $template = encode_json({
                jsonrpc => '2.0', id => 40, method => 'tools/call',
                params => {
                    name => 'authorize',
                    arguments => { tool_name => 'Bash', command => 'pwd', padding => '@PAD@' },
                },
            });
            my $padding_length = $RPC_LINE_LIMIT - (length($template) - length('@PAD@'));
            my $line = $template;
            substr($line, index($line, '@PAD@'), 5, 'P' x $padding_length);
            is(length($line), $RPC_LINE_LIMIT, 'RPC request line constructed at exact 2 MiB bound');
            Latchguard::mcp_send_raw($bounded, $line);
            my $reply_line = Latchguard::mcp_read_line($bounded, 10);
            my $reply = defined $reply_line ? eval { decode_json($reply_line) } : undef;
            expect_permit($reply, 40, 'RPC line of exactly 2 MiB accepted');
            Latchguard::mcp_close($bounded);

            my $over = Latchguard::mcp_start($plugin->{mcp});
            Latchguard::mcp_initialize($over);
            Latchguard::mcp_send_raw($over, '{' . (' ' x $RPC_LINE_LIMIT));
            my @lines = Latchguard::mcp_drain($over, 0.5);
            my @permits = grep { /"result"\s*:/ } @lines;
            is(scalar(@permits), 0, 'RPC line of 2 MiB + 1 rejected without result');
            Latchguard::mcp_close($over);
        }

        done_testing();
    };
}

done_testing();
