% T1 trusted policy program for Trealla Prolog.
%
% Agent-controlled strings never become Prolog source. The Odin service sends
% a fixed line protocol on standard input:
%
%   <count>
%   <hex of allow[0] UTF-8 bytes>
%   ...
%   <hex of allow[count-1] UTF-8 bytes>
%   <hex of request command UTF-8 bytes>
%
% Every line is either decimal ASCII digits (count) or lowercase hex pairs.
% The fixed predicate t1_member/2 compares decoded byte lists with exact,
% case-sensitive equality and prints exactly one marker line. Any malformed
% input fails, so no marker is printed and the service treats the result as
% unavailable.
:- initialization(main, main).

t1_digit(C, V) :-
    ( C >= 48, C =< 57 -> V is C - 48
    ; C >= 97, C =< 102 -> V is C - 97 + 10
    ; C >= 65, C =< 70 -> V is C - 65 + 10
    ; fail ).

t1_hex([], []).
t1_hex([H1,H2|Rest], [B|Bytes]) :-
    t1_digit(H1, D1),
    t1_digit(H2, D2),
    B is (D1 << 4) \/ D2,
    t1_hex(Rest, Bytes).

t1_read(Codes) :-
    read_line_to_codes(user_input, Codes),
    Codes \== end_of_file.

t1_member(X, [Y|_]) :- X == Y.
t1_member(X, [_|T]) :- t1_member(X, T).

t1_lines(0, []) :- !.
t1_lines(N, [Line|Lines]) :-
    N > 0,
    t1_read(Line),
    N1 is N - 1,
    t1_lines(N1, Lines).

main :-
    t1_read(CountLine),
    atom_codes(CountAtom, CountLine),
    atom_number(CountAtom, Count),
    Count >= 0,
    Count =< 64,
    t1_lines(Count, Lines),
    t1_read(RequestLine),
    maplist(t1_hex, Lines, Allowed),
    t1_hex(RequestLine, Request),
    ( t1_member(Request, Allowed)
    -> writeln('LATCHGUARD:PERMIT')
    ;  writeln('LATCHGUARD:DENY')
    ),
    halt.
