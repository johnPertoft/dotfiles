{ pkgs
, lib
, config
, llm-agents
, self
, ...
}:
let
  # Bleeding-edge agent CLIs from numtide/llm-agents.nix (rebuilt daily,
  # prebuilt in cache.numtide.com). Sourcing here so claude-code et al
  # don't lag behind their upstream releases like nixpkgs stable does.
  agents = llm-agents.packages.${pkgs.stdenv.system};

  # MCP server + `jupyter-mcp-lab` launcher (see packages/jupyter-mcp).
  jupyterMcp = self.packages.${pkgs.stdenv.hostPlatform.system}.jupyter-mcp;

  # Auto-discover skills: every subdirectory of ./skills becomes a skill
  # entry. Drop a new <skill-name>/SKILL.md in there and it loads next
  # switch — no edits to this file needed. Per-home modules can merge
  # additional skills into the same option using the attrset form.
  discoverSkills = dir:
    lib.mapAttrs (name: _: dir + "/${name}")
      (lib.filterAttrs (_: v: v == "directory") (builtins.readDir dir));

  # Mutable settings merge helpers (see ./mutable-merge.nix).
  inherit (import ./mutable-merge.nix { inherit pkgs lib; })
    mkMutableMerge jqMerge jqDiff yqTomlMerge;

  # Claude Code status line scripts (see ./statusline/). jq is pinned so the
  # scripts don't depend on whatever happens to be on PATH.
  statusLineScript = pkgs.writeShellScript "claude-statusline" ''
    export PATH=${lib.makeBinPath [ pkgs.jq ]}:$PATH
    ${builtins.readFile ./statusline/statusline.sh}
  '';
  subagentStatusLineScript = pkgs.writeShellScript "claude-subagent-statusline" ''
    exec ${lib.getExe pkgs.jq} -c -f ${./statusline/subagent-statusline.jq}
  '';

  # Claude Code: merge shared settings + host-specific extraSettings into one JSON.
  claudeNixSettings =
    (pkgs.formats.json { }).generate "claude-settings.json"
      (lib.recursiveUpdate config.programs.claude-code.settings
        config.programs.claude-code.extraSettings);
in
{
  # Opt-in `claude-copilot` launcher: the same Claude Code, routed through a
  # GitHub Copilot subscription. Enabled per home (see homes/john.pertoft).
  imports = [ ./claude-copilot.nix ];

  options.programs.claude-code.extraSettings = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = { };
    description = ''
      Host-specific Claude Code settings merged on top of the shared
      programs.claude-code.settings during activation. Use this for settings
      that should not apply to every host (e.g. work-specific marketplaces).
    '';
  };

  config = {
    home.packages = [
      # Local inference runtime (llama-cli, llama-server, ...). From nixpkgs
      # rather than the llm-agents flake, which only ships agent CLIs.
      pkgs.llama-cpp

      # pi (earendil-works/pi): terminal coding agent with multi-model
      # support. Installed as a bare package — unlike claude-code/codex/
      # antigravity-cli/opencode below, home-manager 26.05 ships no `programs.pi`
      # module, so it can't opt into the shared MCP servers via
      # enableMcpIntegration. Configure MCP for it manually if needed.
      agents.pi

      # copilot-cli: GitHub Copilot in the terminal. No home-manager module
      # in 26.05, so installed as a bare package (no MCP integration).
      agents.copilot-cli

      # ai: one-shot terminal prompt wrapping `claude -p` (reuses its login,
      # MCP off, terse output). Lives here alongside the agent CLIs it shells out to.
      self.packages.${pkgs.stdenv.hostPlatform.system}.ai

      # Puts `jupyter-mcp-lab` on PATH for the jupyter MCP server below.
      jupyterMcp
    ];

    # Shared MCP servers, defined once and fanned out to every client below
    # via enableMcpIntegration. Each module transforms the generic schema
    # into its native config format. Per-tool overrides remain possible
    # through `programs.<tool>.mcpServers` / `.settings.mcp_servers`, which
    # take precedence over these shared definitions.
    programs.mcp = {
      enable = true;
      servers = {
        # Skip a flaky test that asserts "Error" is not a substring of a
        # randomly-picked /nix/store text file — fails when the picked
        # file legitimately contains the word. Fixed upstream in
        # utensils/mcp-nixos#154 but not yet in nixpkgs' 2.4.3 pin.
        nixos.command = lib.getExe (pkgs.mcp-nixos.overridePythonAttrs (old: {
          disabledTests = (old.disabledTests or [ ]) ++ [ "test_read_text_file" ];
        }));
        context7.command = lib.getExe pkgs.context7-mcp;
        # Live JupyterLab notebooks. Needs `jupyter-mcp-lab` running in the
        # project first; see packages/jupyter-mcp.
        jupyter.command = lib.getExe jupyterMcp;
      };
    };

    programs.claude-code = {
      enable = true;
      package = agents.claude-code;

      enableMcpIntegration = true;

      # Nix-managed settings. programs.claude-code.settings is used here for
      # its type (JSON-serialisable attrset) and to keep the intent clear.
      # The symlink it would normally generate is suppressed below — the
      # activation script merges into a mutable file instead.
      #
      # Deliberately excluded (written by Claude Code's own /theme and /plugin
      # UI commands — including them would silently revert user changes):
      #   theme, enabledPlugins
      settings = {
        permissions.defaultMode = "auto";
        skipAutoPermissionPrompt = true;
        autoUpdatesChannel = "stable";
        voice = {
          enabled = true;
          mode = "hold";
        };
        statusLine = {
          type = "command";
          command = "${statusLineScript}";
          # Event-driven updates go quiet while the main session waits on
          # background subagents; re-run on a timer so git state stays fresh.
          refreshInterval = 5;
        };
        # Custom row per subagent in the agent panel below the prompt.
        # https://code.claude.com/docs/en/statusline#subagent-status-lines
        subagentStatusLine = {
          type = "command";
          command = "${subagentStatusLineScript}";
        };
      };

      # TODO: codex, antigravity-cli and opencode also expose a `skills`
      # option with the same shape. Not sharing yet because skills often
      # encode agent-specific assumptions (e.g. "use the Plan tool") that don't
      # translate across CLIs. Revisit once there are real skills to
      # classify — options for sharing later:
      #   - Manual opt-in: list specific skill paths per client.
      #   - Split dir: ./skills/shared/ vs ./skills/claude-only/.
      skills = discoverSkills ./skills;
    };

    programs.codex = {
      enable = true;
      package = agents.codex;

      enableMcpIntegration = true;

      settings.approval_policy = "on-request";
    };

    # gemini-cli was renamed upstream to antigravity-cli (Google rebrand).
    programs.antigravity-cli = {
      enable = true;
      package = agents.antigravity-cli;

      enableMcpIntegration = true;
    };

    programs.opencode = {
      enable = true;
      package = agents.opencode;

      enableMcpIntegration = true;

      # The Nix-installed binary lives in the read-only store, so opencode's
      # self-updater can only ever fail noisily. Package updates come from
      # bumping the llm-agents input instead.
      settings.autoupdate = false;

      # No mutable-merge activation entry here, and none is needed — do not
      # add one by analogy with claude-code and codex below. Those need it
      # because they write runtime state back into the very file Nix owns.
      # opencode keeps the two apart:
      #   config  -> ~/.config/opencode/       (declarative, Nix-owned)
      #   state   -> ~/.local/state/opencode/  (kv.json: theme + TUI prefs,
      #                                         model.json, prompt history)
      #   secrets -> ~/.local/share/opencode/  (auth.json, session db)
      # so interactive changes never collide with the store symlink.
      #
      # For hand-edited *config*, opencode reads both opencode.json and
      # opencode.jsonc from the config dir and deep-merges them, with .jsonc
      # winning on conflicts. Nix owns the .json; drop an opencode.jsonc next
      # to it as a personal override layer. Verified against 1.18.30 that the
      # loader follows the /nix/store symlink and merges correctly.
      #
      # `tui` is deliberately unset. It generates tui.json, the declarative
      # half of the TUI config (theme, keybinds, scroll_speed, diff_style,
      # cursor, mouse, attention, plugin...). The theme resolves as
      # `config.theme ?? kv.get("theme")`, so setting tui.theme here would
      # silently freeze whatever the user picks in /themes. Note there is no
      # tui.jsonc — the .jsonc escape hatch above does not apply to it.
      #
      # Never put `theme`, `keybinds` or `tui` in `settings` above. opencode
      # migrates those keys out of opencode.json on startup: it writes a
      # tui.json, rewrites the source file and leaves a .tui-migration.bak.
      # That is the one code path that would try to write through the store
      # symlink.
    };

    # Suppress the read-only symlinks that the upstream modules would generate
    # from settings/MCP integration — the activation scripts below write
    # mutable copies instead, so tools can still write back to their configs.
    home.file."${config.programs.claude-code.configDir}/settings.json".enable =
      lib.mkForce false;
    home.file.".codex/config.toml".enable =
      lib.mkForce false;

    home.activation.mergeClaudeSettings = mkMutableMerge {
      label = "claude settings.json";
      nixFile = claudeNixSettings;
      liveFile = "${config.home.homeDirectory}/.claude/settings.json";
      mergeCmd = jqMerge;
      diffCmd = jqDiff;
    };

    home.activation.mergeCodexConfig = mkMutableMerge {
      label = "codex config.toml";
      nixFile = config.home.file.".codex/config.toml".source;
      liveFile = "${config.home.homeDirectory}/.codex/config.toml";
      mergeCmd = yqTomlMerge;
    };
  };
}
