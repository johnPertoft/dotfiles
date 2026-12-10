{ pkgs
, lib
, coreutils
, uv
, python313
, ...
}:
# Jupyter MCP (datalayer/jupyter-mcp-server): lets agents edit and run cells in
# a live JupyterLab notebook. Two halves share a port + token:
#
#   jupyter-mcp-lab     Start JupyterLab (with real-time collaboration, which
#                       the MCP server needs) in the current project. Uses
#                       `uv run`, so the kernel sees the project's own env.
#   jupyter-mcp-server  The stdio MCP server, registered for every agent CLI
#                       via programs.mcp in modules/home-manager/llm.
#
# The server isn't in nixpkgs and its dependency tree (pycrdt, datalayer-*,
# code-sandboxes, ...) is a lot to package, so it runs through uvx at a pinned
# version instead. The interpreter is pinned to nix's 3.13: left alone, uv
# picks a free-threaded 3.14t with no pycrdt wheel and fails to build it.
#
# The token is generated on first use and kept in a 0600 state file, so it
# never enters the Nix store.
let
  serverVersion = "2.2.6";

  common = ''
    state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/jupyter-mcp"
    token_file="$state_dir/token"
    port="''${JUPYTER_MCP_PORT:-8888}"

    ensure_token() {
      if [[ ! -s "$token_file" ]]; then
        mkdir -p "$state_dir"
        (umask 077 && head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$token_file")
      fi
    }
  '';

  server = pkgs.writeShellApplication {
    name = "jupyter-mcp-server";
    runtimeInputs = [ coreutils uv ];
    text = common + ''
      ensure_token
      export JUPYTER_URL="''${JUPYTER_URL:-http://127.0.0.1:$port}"
      JUPYTER_TOKEN="''${JUPYTER_TOKEN:-$(cat "$token_file")}"
      export JUPYTER_TOKEN
      export ALLOW_IMG_OUTPUT="''${ALLOW_IMG_OUTPUT:-true}"
      exec uvx --quiet --python ${lib.getExe python313} \
        --from 'jupyter-mcp-server==${serverVersion}' \
        jupyter-mcp-server "$@"
    '';
  };

  lab = pkgs.writeShellApplication {
    name = "jupyter-mcp-lab";
    runtimeInputs = [ coreutils uv ];
    text = common + ''
      ensure_token
      # Inside a uv project this layers the Jupyter bits on top of the
      # project env (and its own Python pin -- passing --python there would
      # make uv recreate the project venv). Elsewhere it builds a throwaway
      # env on the pinned interpreter.
      python_args=()
      dir="$PWD"
      while [[ "$dir" != / && ! -f "$dir/pyproject.toml" ]]; do
        dir="$(dirname "$dir")"
      done
      if [[ ! -f "$dir/pyproject.toml" ]]; then
        python_args=(--python ${lib.getExe python313})
      fi
      exec uv run "''${python_args[@]}" \
        --with jupyterlab \
        --with 'jupyter-collaboration>=4' \
        --with jupyter-mcp-tools \
        --with ipykernel \
        jupyter lab \
        --ServerApp.ip=127.0.0.1 \
        --ServerApp.port="$port" \
        --ServerApp.port_retries=0 \
        --IdentityProvider.token="$(cat "$token_file")" \
        "$@"
    '';
  };
in
pkgs.symlinkJoin {
  name = "jupyter-mcp";
  paths = [ server lab ];
  meta.mainProgram = "jupyter-mcp-server";
}
