:- module(wire, [parse/2, decode_utf8/2, send/2, recv/2, denial/1, scope/1, unavailable/1]).
:- use_module(library(http/json)).
:- use_module(library(readutil)).
:- use_module(library(apply), [maplist/2]).
:- use_module(library(dcg/basics), [eos//0]).

scope("LATCHGUARD: outside authorized scope. Permitted: Bash with exact command 'printf LATCHGUARD_OK'.").
unavailable("LATCHGUARD: authorization unavailable or invalid. Permitted scope: Bash with exact command 'printf LATCHGUARD_OK'.").
denial(Body) :-
    scope(Reason),
    Body = _{hookSpecificOutput:_{hookEventName:"PreToolUse",permissionDecision:"deny",
                                  permissionDecisionReason:Reason}}.

% The SWI JSON reader accepts extensions. Require one complete JSON value first.
parse(Text, Value) :-
    string_codes(Text, Codes),
    phrase((ws, value, ws, eos), Codes),
    atom_json_dict(Text, Value, []).

ws --> [C], {memberchk(C,[9,10,13,32])}, !, ws.
ws --> [].
value --> [123], !, ws, object.
value --> [91], !, ws, array.
value --> [34], !, chars.
value --> "true", !.
value --> "false", !.
value --> "null", !.
value --> sign, integral, fraction, exponent.
object --> [125], !.
object --> pair, pairs.
pair --> [34], chars, ws, [58], ws, value, ws.
pairs --> [125], !.
pairs --> [44], ws, pair, pairs.
array --> [93], !.
array --> value, ws, items.
items --> [93], !.
items --> [44], ws, value, ws, items.
chars --> [34], !.
chars --> [92], !, escape, chars.
chars --> [C], {C>=32}, chars.
escape --> [117], !, hex, hex, hex, hex.
escape --> [C], {memberchk(C,[34,47,92,98,102,110,114,116])}.
hex --> [C], {code_type(C,xdigit(_))}.
sign --> [45], !.
sign --> [].
integral --> [48], !.
integral --> [C], {between(49,57,C)}, digits.
digit --> [C], {between(48,57,C)}.
digits --> digit, !, digits.
digits --> [].
fraction --> [46], !, digit, digits.
fraction --> [].
exponent --> [C], {memberchk(C,[69,101])}, !, exp_sign, digit, digits.
exponent --> [].
exp_sign --> [C], {memberchk(C,[43,45])}, !.
exp_sign --> [].

send(Stream, Value) :-
    json_write_dict(Stream, Value, [width(0)]), nl(Stream), flush_output(Stream).
% Re-encoding rejects noncanonical and malformed byte sequences.
decode_utf8(Raw, Text) :-
    string_codes(Raw, Bytes), string_bytes(Text, Bytes, utf8),
    string_bytes(Text, Canonical, utf8), Bytes == Canonical,
    string_codes(Text, Codes), maplist(scalar, Codes).
scalar(C) :- C =< 0x10ffff, (C < 0xd800 ; C > 0xdfff).

recv(Stream, Dict) :-
    read_line_to_string(Stream, Line), string(Line), decode_utf8(Line, Text), parse(Text, Dict), is_dict(Dict).
