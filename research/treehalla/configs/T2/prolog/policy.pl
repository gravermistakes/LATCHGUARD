% Trusted Trealla Prolog policy program for T2 (embedded engine).
%
% Narrow engine-independent policy interface:
%   initialize(trusted_engine_configuration)  -- service consults this file
%   authorize(validated_allow_list, validated_request) -- authorize/2 below
%   reset_or_discard_request_state()          -- no asserted facts; no state
%   shutdown()                                -- pl_destroy in the service
%
% The Odin service sends only lowercase hex atoms generated from validated
% policy entries and the request command. Untrusted command text is never
% inserted into Prolog source or turned into a goal.

:- module(latchguard_t2, [authorize/2]).

authorize(AllowedHex, RequestHex) :-
    atom_codes(RequestHex, RequestCodes),
    decode_hex(RequestCodes, Request),
    hex_member(AllowedHex, Request).

hex_member([Entry|_], Bytes) :-
    atom_codes(Entry, EntryCodes),
    decode_hex(EntryCodes, Bytes),
    !.
hex_member([_|Rest], Bytes) :-
    hex_member(Rest, Bytes).

decode_hex([], []) :- !.
decode_hex([High, Low | Rest], [Byte | Bytes]) :-
    hex_digit(High, HighValue),
    hex_digit(Low, LowValue),
    Byte is HighValue * 16 + LowValue,
    decode_hex(Rest, Bytes).

hex_digit(Code, Value) :-
    Code >= 48, Code =< 57,
    !,
    Value is Code - 48.
hex_digit(Code, Value) :-
    Code >= 97, Code =< 102,
    !,
    Value is Code - 97 + 10.
