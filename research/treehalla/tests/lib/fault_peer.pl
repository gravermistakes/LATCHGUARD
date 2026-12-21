#!/usr/bin/perl
# Configurable faulty private-service peer used by tests/faults.t.
# It reads its mode from <its own directory>/mode.txt and answers the private
# MCP handshake. Every response is either a protocol violation, a timeout, or
# a malformed verdict that the hook must reject (fail closed).
use strict;
use warnings;

use JSON::PP qw(encode_json decode_json);
use Time::HiRes qw(sleep);

my $dir = $0;
$dir =~ s{/[^/]*$}{};
$dir = '.' unless length $dir;
my $mode = 'crash';
if (open(my $mode_file, '<', "$dir/mode.txt")) {
    local $/;
    $mode = <$mode_file>;
    close($mode_file);
    $mode =~ s/\s+//g;
}

my $false = JSON::PP::false;
my $true = JSON::PP::true;

sub emit {
    my ($object) = @_;
    print STDOUT encode_json($object), "\n";
}

sub result_reply {
    my ($id, $text) = @_;
    return {
        jsonrpc => '2.0',
        id => $id,
        result => { content => [ { type => 'text', text => $text } ], isError => $false },
    };
}

sub denial_text {
    my ($decision, $reason, $hook_event, $extra) = @_;
    my %hook = (
        hookEventName => $hook_event // 'PreToolUse',
        permissionDecision => $decision,
        permissionDecisionReason => $reason,
    );
    $hook{extra} = $extra if defined $extra;
    return encode_json({ hookSpecificOutput => \%hook });
}

if ($mode eq 'crash') {
    exit 1;
}
if ($mode eq 'exit-silent') {
    exit 0;
}
if ($mode eq 'timeout') {
    open(my $pid_file, '>', "$dir/fault.pid") or exit 1;
    print {$pid_file} "$$\n";
    close($pid_file);
    sleep 60;
    exit 0;
}

binmode(STDIN);
binmode(STDOUT);
$| = 1;

while (defined(my $line = <STDIN>)) {
    chomp $line;
    next if $line =~ /^\s*$/;
    my $request = eval { decode_json($line) };
    next unless ref($request) eq 'HASH';
    my $id = $request->{id};
    my $method = $request->{method} // '';

    if ($method eq 'initialize') {
        exit 0 if $mode eq 'disconnect-init';
        if ($mode eq 'malformed-init') {
            print STDOUT "not json\n";
            next;
        }
        if ($mode eq 'empty-init') {
            print STDOUT "\n";
            next;
        }
        if ($mode eq 'wrong-id-init') {
            emit({ jsonrpc => '2.0', id => 77, result => {
                protocolVersion => '2025-11-25',
                capabilities => { tools => {} },
                serverInfo => { name => 'fault-peer', version => '1' },
            } });
            next;
        }
        my $result = {
            protocolVersion => '2025-11-25',
            capabilities => { tools => {} },
            serverInfo => { name => 'fault-peer', version => '1' },
        };
        $result->{protocolVersion} = '1999-01-01' if $mode eq 'bad-version';
        delete $result->{serverInfo} if $mode eq 'missing-server-info';
        emit({ jsonrpc => '2.0', id => $id, result => $result });
        next;
    }
    next if $method eq 'notifications/initialized';
    next unless $method eq 'tools/call';

    exit 0 if $mode eq 'disconnect';
    if ($mode eq 'malformed') {
        print STDOUT "not json\n";
        next;
    }
    if ($mode eq 'empty-content') {
        emit({ jsonrpc => '2.0', id => $id, result => { content => [], isError => $false } });
        next;
    }
    if ($mode eq 'error-flag') {
        emit({ jsonrpc => '2.0', id => $id, result => {
            content => [ { type => 'text', text => '{}' } ], isError => $true,
        } });
        next;
    }
    if ($mode eq 'unexpected') {
        emit(result_reply($id, '{"other":1}'));
        next;
    }
    if ($mode eq 'explicit-allow') {
        emit(result_reply($id, '{"allow":true,"permitted":true}'));
        next;
    }
    if ($mode eq 'extra-block') {
        emit({ jsonrpc => '2.0', id => $id, result => {
            content => [ { type => 'text', text => '{}' }, { type => 'text', text => '{}' } ],
            isError => $false,
        } });
        next;
    }
    if ($mode eq 'wrong-id') {
        emit(result_reply($id + 100, '{}'));
        next;
    }
    if ($mode eq 'jsonrpc-error') {
        emit({ jsonrpc => '2.0', id => $id, error => { code => -32603, message => 'boom' } });
        next;
    }
    if ($mode eq 'structured') {
        emit({ jsonrpc => '2.0', id => $id, result => {
            content => [ { type => 'text', text => '{}' } ],
            structuredContent => { permitted => $true },
            isError => $false,
        } });
        next;
    }
    if ($mode eq 'structured-null') {
        emit({ jsonrpc => '2.0', id => $id, result => {
            content => [ { type => 'text', text => '{}' } ],
            structuredContent => undef,
            isError => $false,
        } });
        next;
    }
    if ($mode eq 'invalid-utf8-extra') {
        print STDOUT '{"jsonrpc":"2.0","id":', encode_json($id),
            ',"result":{"content":[{"type":"text","text":"{}"}],'
            . '"isError":false,"extra":"', "\xFF", '"}}', "\n";
        next;
    }
    if ($mode eq 'invalid-utf8-denial') {
        my $inner = '{"hookSpecificOutput":{"hookEventName":"PreToolUse",'
            . '"permissionDecision":"deny","permissionDecisionReason":'
            . '"LATCHGUARD: outside authorized scope. Permitted: pwd.' . "\xFF" . '"}}';
        $inner =~ s/\\/\\\\/g;
        $inner =~ s/"/\\"/g;
        print STDOUT '{"jsonrpc":"2.0","id":', encode_json($id),
            ',"result":{"content":[{"type":"text","text":"', $inner,
            '"}],"isError":false}}', "\n";
        next;
    }
    if ($mode =~ /^long-(\d+)$/) {
        my $target = $1;
        my $base = encode_json(result_reply($id, '{}'));
        die "long-response target too small\n" if length($base) > $target;
        print STDOUT $base, (' ' x ($target - length($base))), "\n";
        next;
    }
    if ($mode eq 'bad-prefix') {
        emit(result_reply($id, denial_text('deny', 'ALLOWED')));
        next;
    }
    if ($mode eq 'bad-decision') {
        emit(result_reply($id, denial_text('allow', 'LATCHGUARD: outside authorized scope. Permitted: pwd.')));
        next;
    }
    if ($mode eq 'bad-hook-event') {
        emit(result_reply($id, denial_text('deny', 'LATCHGUARD: outside authorized scope. Permitted: pwd.', 'PostToolUse')));
        next;
    }
    if ($mode eq 'extra-denial-key') {
        emit(result_reply($id, denial_text('deny', 'LATCHGUARD: outside authorized scope. Permitted: pwd.', 'PreToolUse', 1)));
        next;
    }
    if ($mode eq 'extra-top-key') {
        emit(result_reply($id, encode_json({
            hookSpecificOutput => {
                hookEventName => 'PreToolUse',
                permissionDecision => 'deny',
                permissionDecisionReason => 'LATCHGUARD: outside authorized scope. Permitted: pwd.',
            },
            extra => 1,
        })));
        next;
    }
    if ($mode eq 'wrong-content-type') {
        emit({ jsonrpc => '2.0', id => $id, result => {
            content => [ { type => 'image', text => '{}' } ], isError => $false,
        } });
        next;
    }
    emit(result_reply($id, '{}'));
}
exit 0;
