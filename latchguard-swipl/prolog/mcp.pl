:- use_module(wire).
:- use_module(library(http/json)).
:- initialization(main, main).

main :- set_stream(user_input, encoding(octet)), set_stream(user_output, encoding(utf8)),
    (catch(loop(new), _, true) -> true ; true).

loop(State) :-
    recv(user_input, Q), Q.jsonrpc == "2.0",
    ( get_dict(id,Q,ID) ->
        ( State == new -> Q.method == "initialize", init(Q.params, Result), Next=initialized,
                          Reply=_{result:Result}
        ; State == ready, dispatch(Q, Reply), Next=ready ),
        send(user_output, Reply.put(_{jsonrpc:"2.0",id:ID}))
    ; ( State == initialized, Q.method == "notifications/initialized" -> Next=ready ; Next=State )
    ),
    loop(Next).

version("2024-11-05").
version("2025-03-26").
version("2025-06-18").
version("2025-11-25").
init(P,R) :-
    string(P.protocolVersion), is_dict(P.capabilities), string(P.clientInfo.name), string(P.clientInfo.version),
    (version(P.protocolVersion) -> V=P.protocolVersion ; V="2025-11-25"),
    R=_{protocolVersion:V,capabilities:_{tools:_{}},serverInfo:_{name:"latchguard-swipl",version:"0.1.0"}}.

dispatch(Q, R) :-
    ( Q.method == "ping" -> R=_{result:_{}}
    ; Q.method == "tools/list" ->
        S=_{'$schema':"https://json-schema.org/draft/2020-12/schema",type:"object",
            properties:_{tool_name:_{default:null},command:_{default:null}}},
        T=_{name:"authorize",description:"Check a proposed tool request against the local demonstration policy.",inputSchema:S},
        R=_{result:_{tools:[T]}}
    ; Q.method == "tools/call" -> call_tool(Q,R)
    ; R=_{error:_{code: -32601,message:"Method not found"}} ).

call_tool(Q,R) :-
    ( get_dict(params,Q,P), is_dict(P), get_dict(name,P,"authorize") ->
        ( get_dict(arguments,P,A) -> true ; A=_{} ),
        ( is_dict(A) -> authorize(A,Text), R=_{result:_{content:[_{type:"text",text:Text}],isError:false}}
        ; R=_{error:_{code: -32602,message:"invalid arguments"}} )
    ; R=_{error:_{code: -32602,message:"tool not found"}} ).

authorize(A, "{}") :- get_dict(tool_name,A,"Bash"), get_dict(command,A,"printf LATCHGUARD_OK"), !.
authorize(_, Text) :- denial(D), atom_json_dict(Atom,D,[width(0)]), atom_string(Atom,Text).
