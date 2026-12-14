:- use_module(wire).
:- use_module(library(process)).
:- use_module(library(time)).
:- use_module(library(readutil)).
:- use_module(library(lists), [member/2]).
:- initialization(main, main).

% Must match MAX_EVENT_BYTES in the Rust hook. One byte over the limit rejects the
% whole event; a truncated prefix is never parsed.
max_event_bytes(1048576).

read_event(Raw) :-
    set_stream(user_input, encoding(octet)),
    max_event_bytes(MaxBytes),
    Limit is MaxBytes + 1,
    read_string(user_input, Limit, Raw),
    string_length(Raw, Bytes),
    Bytes =< MaxBytes.

main :-
    ( catch((read_event(Raw), decode_utf8(Raw,Text),
             parse(Text,E), event_args(E,Args),
             call_with_time_limit(8, consult_peer(Args,Verdict))), _, fail)
    -> finish(Verdict)
    ; unavailable(Message), block(Message) ).
finish(permit) :- writeln('{}').
finish(deny(Message)) :- block(Message).
block(Message) :- format(user_error,'~s~n',[Message]), halt(2).

event_args(E,A) :-
    is_dict(E), E.hook_event_name == "PreToolUse", string(E.tool_name), is_dict(E.tool_input),
    Base=_{tool_name:E.tool_name},
    (get_dict(command,E.tool_input,C) -> A=Base.put(command,C) ; A=Base).

consult_peer(Args,Verdict) :-
    source_file(consult_peer(_,_), File), file_directory_name(File,Dir),
    directory_file_path(Dir,'../bin/latchguard-mcp',Peer),
    setup_call_cleanup(
        process_create(Peer,[],[process(PID),stdin(pipe(To)),stdout(pipe(From)),stderr(null)]),
        exchange(To,From,Args,Verdict),
        cleanup(PID,To,From)).

cleanup(PID,To,From) :-
    catch(process_kill(PID,kill),_,true),
    catch(close(To,[force(true)]),_,true), catch(close(From,[force(true)]),_,true),
    process_wait(PID,_).

exchange(To,From,Args,Verdict) :-
    set_stream(To, encoding(utf8)), set_stream(From, encoding(octet)),
    Init=_{protocolVersion:"2025-11-25",capabilities:_{},clientInfo:_{name:"latchguard-swipl",version:"0.2.0"}},
    request(To,From,0,"initialize",Init,Info),
    string(Info.protocolVersion), memberchk(Info.protocolVersion,["2024-11-05","2025-03-26","2025-06-18","2025-11-25"]),
    is_dict(Info.capabilities), string(Info.serverInfo.name), string(Info.serverInfo.version),
    send(To,_{jsonrpc:"2.0",method:"notifications/initialized"}),
    request(To,From,1,"tools/call",_{name:"authorize",arguments:Args},Reply),
    (get_dict(isError,Reply,Error) -> memberchk(Error,[false,null]) ; true),
    (get_dict(structuredContent,Reply,S) -> S == null ; true),
    Reply.content=[Item], Item.type == "text", string(Item.text),
    ( Item.text == "{}" -> Verdict=permit
    ; denial_shape(Item.text, Reason), Verdict=deny(Reason) ).

% A denial is accepted only in the documented shape, and only with the fixed prefix.
denial_shape(Text, Reason) :-
    parse(Text, Body),
    dict_pairs(Body, _, Pairs),
    Pairs = [Key-Hook],
    Key == hookSpecificOutput,
    is_dict(Hook),
    dict_pairs(Hook, _, HookPairs),
    findall(HookKey, member(HookKey-_, HookPairs), HookKeys),
    msort(HookKeys, [hookEventName,permissionDecision,permissionDecisionReason]),
    get_dict(hookEventName, Hook, "PreToolUse"),
    get_dict(permissionDecision, Hook, "deny"),
    get_dict(permissionDecisionReason, Hook, Reason),
    string(Reason),
    scope_prefix(Prefix),
    string_concat(Prefix, _, Reason).

request(To,From,ID,M,P,R) :-
    send(To,_{jsonrpc:"2.0",id:ID,method:M,params:P}),
    recv(From,Reply), Reply.jsonrpc == "2.0", Reply.id == ID,
    \+ get_dict(error,Reply,_), R=Reply.result, is_dict(R).
