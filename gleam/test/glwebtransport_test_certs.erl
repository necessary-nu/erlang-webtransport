%%% Test-only self-signed certificate generator for the glwebtransport tests.
%%% Writes a throwaway cert/key PEM pair to a temp directory and returns the two
%%% file paths as binaries (WebTransport's `certfile'/`keyfile' options take
%%% PEM paths). Adapted from glquic's `glquic_test_certs'.
-module(glwebtransport_test_certs).
-export([generate/0]).

generate() ->
    Dir = filename:join(
        "/tmp",
        "glwt_test_" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))
    ),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    CertFile = filename:join(Dir, "cert.pem"),
    KeyFile = filename:join(Dir, "key.pem"),
    Cmd = lists:flatten(
        io_lib:format(
            "openssl req -x509 -newkey rsa:2048 -keyout ~s -out ~s "
            "-days 1 -nodes -subj '/CN=localhost' 2>/dev/null",
            [KeyFile, CertFile]
        )
    ),
    _ = os:cmd(Cmd),
    {list_to_binary(CertFile), list_to_binary(KeyFile)}.
