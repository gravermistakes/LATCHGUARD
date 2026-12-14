:- module(policy, [authorize/2, policy_file/1, scope_notice/1, supported_command/1, scope_message/2]).
% Operator-configured authorization. The policy is <plugin root>/policy.json:
% {"version": 1, "allow": ["<exact command>", ...]}. It is re-read and fully
% re-validated for every decision. An unsupported entry invalidates the whole
% document, so no partial grant can occur.
:- use_module(library(apply), [maplist/2]).
:- use_module(library(lists), [member/2]).
:- use_module(wire, [parse/2, decode_utf8/2, scope_prefix/1, unavailable/1]).

max_entries(64).
max_entry_bytes(128).
max_policy_bytes(65536).
max_quoted_entries(8).

% Resolved from this module file, never from the process working directory:
% <plugin root>/prolog/policy.pl -> <plugin root>/policy.json
policy_file(Path) :-
    source_file(authorize(_,_), File),
    file_directory_name(File, PrologDir),
    directory_file_path(PrologDir, '..', Root),
    directory_file_path(Root, 'policy.json', Path).

% Verdict is permit, deny(Message) or error (policy unavailable -> fail closed).
authorize(Args, Verdict) :-
    ( policy_allow(Allow) ->
        ( valid_request(Args, Command), memberchk(Command, Allow) ->
            Verdict = permit
        ; scope_message(Allow, Message), Verdict = deny(Message) )
    ; Verdict = error ).

valid_request(Args, Command) :-
    is_dict(Args),
    get_dict(tool_name, Args, "Bash"),
    get_dict(command, Args, Command),
    string(Command).

policy_allow(Allow) :-
    policy_file(Path),
    catch(read_policy(Path, Allow), _, fail).

read_policy(Path, Allow) :-
    % exists_file/1 is true only for a regular file (or a symlink to one), so a
    % directory, FIFO or device is rejected before open/4 could block on it.
    exists_file(Path),
    max_policy_bytes(MaxBytes),
    Limit is MaxBytes + 1,
    setup_call_cleanup(open(Path, read, Stream, [type(binary)]),
                       read_bounded(Stream, Limit, Raw),
                       close(Stream)),
    string_length(Raw, Bytes),
    Bytes =< MaxBytes,
    decode_utf8(Raw, Text),
    parse(Text, Dict),
    valid_policy(Dict, Allow).

valid_policy(Dict, Allow) :-
    is_dict(Dict),
    dict_pairs(Dict, _, Pairs),
    findall(Key, member(Key-_, Pairs), Keys),
    msort(Keys, [allow, version]),
    get_dict(version, Dict, Version),
    integer(Version),
    Version =:= 1,
    get_dict(allow, Dict, Allow),
    is_list(Allow),
    maplist(string, Allow),
    max_entries(MaxEntries),
    length(Allow, Count),
    Count =< MaxEntries,
    maplist(entry_within_limit, Allow),
    maplist(supported_command, Allow),
    sort(Allow, Unique),
    length(Unique, Count).

% Reads at most Limit bytes, so a file that grows after the check cannot make the
% service buffer more than one byte past the limit.
read_bounded(Stream, Limit, Raw) :-
    read_string(Stream, Limit, Raw).

entry_within_limit(Entry) :-
    max_entry_bytes(MaxBytes),
    string_length(Entry, Length),
    Length =< MaxBytes.

% The four supported literal command forms.
supported_command("pwd").
supported_command("git status").
supported_command("git status --short").
supported_command(Command) :-
    string_concat("printf ", Token, Command),
    Token \== "",
    string_codes(Token, Codes),
    Codes \== [],
    maplist(token_char, Codes).

token_char(Code) :-
    ( Code >= 0'0, Code =< 0'9
    ; Code >= 0'A, Code =< 0'Z
    ; Code >= 0'a, Code =< 0'z
    ; Code =:= 0'_
    ).

% Session-start notice. It lists the commands of a policy that already passed
% validation, so it can never advertise a command the gate would not permit.
scope_notice(Message) :-
    ( policy_allow(Allow) ->
        ( Allow == [] -> Shown = "none" ; atomic_list_concat(Allow, ', ', Shown) ),
        string_concat("Latchguard restricts executable tool calls. Authorized: ", Shown, Head),
        string_concat(Head, ". Ask the operator for expanded scope.", Message)
    ; unavailable(Message)
    ).

scope_message(Allow, Message) :-
    scope_prefix(Prefix),
    ( Allow == [] ->
        string_concat(Prefix, " Permitted: none.", Message)
    ; length(Allow, Count),
      max_quoted_entries(Max),
      ( Count > Max -> length(Shown, Max), append(Shown, _, Allow) ; Shown = Allow ),
      atomic_list_concat(Shown, ', ', Joined),
      ( Count > Max -> ExtraCount is Count - Max, format(string(Extra), ' (+~w more)', [ExtraCount])
      ; Extra = "" ),
      string_concat(Prefix, " Permitted: ", Head),
      string_concat(Head, Joined, Body),
      string_concat(Body, Extra, WithExtra),
      string_concat(WithExtra, ".", Message)
    ).
