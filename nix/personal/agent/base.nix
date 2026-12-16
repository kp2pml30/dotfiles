{
  config,
  lib,
  inputs,
  rootPath,
  linkTree,
  pkgs,
  ...
}:
let
  cfg = config.kp2pml30;

  prompts = rootPath + "/agents/prompts";
  output-styles = rootPath + "/agents/claude/output-styles";
  accounts = lib.filterAttrs (_: account: account.agent.enable) cfg.accounts;

  text-to-prompt-part =
    path: t:
    let
      stripped = lib.removeSuffix "\n" t;
      splt = builtins.split "/" path;
      path-name = lib.removeSuffix ".md" (builtins.elemAt splt (builtins.length splt - 1));
    in
    if builtins.substring 0 3 stripped == "---" then
      stripped
    else
      "---\nname: ${path-name}\n---\n\n" + stripped;

  # one blank line between sections, regardless of how each file ends
  stitch =
    parts: lib.concatMapStringsSep "\n" (p: text-to-prompt-part p (builtins.readFile p)) parts + "\n";

  yaClient = inputs.ya-coder.packages.${pkgs.stdenv.hostPlatform.system}.client;
  harnessSocket = inputs.self.nixosConfigurations.nanopi-m5.config.kp2pml30.ya-coder.socket;
  # The harness runs on nanopi-m5; its TUI runs here over a forwarded socket
  yaTui = pkgs.writeShellScriptBin "ya-tui" ''
    set -eu
    dir=$(mktemp -d "''${XDG_RUNTIME_DIR:?}/ya-tui.XXXXXX")
    trap '${pkgs.openssh}/bin/ssh -S "$dir/ctl" -O exit nanopi 2>/dev/null; rm -rf "$dir"' EXIT
    ${pkgs.openssh}/bin/ssh -fNM -S "$dir/ctl" -o ExitOnForwardFailure=yes \
      -L "$dir/sock:${harnessSocket}" ${cfg.username}@nanopi-m5.ts.kp2pml30.moe
    ${lib.getExe yaClient} coder --socket "$dir/sock" "$@"
  '';
in
{
  config = lib.mkIf cfg.agent.enable {
    # Scratchpads on disk, not the RAM-backed /tmp; emptied at boot only: a plain `D` also fires on switch
    systemd.tmpfiles.rules = lib.concatMap (
      name:
      let
        rule = "/var/tmp/claude-${name} 0700 ${name} ${config.users.users.${name}.group} -";
      in
      [
        "D! ${rule}"
        "d ${rule}"
      ]
    ) (lib.attrNames accounts);
    environment.variables.CLAUDE_CODE_TMPDIR = "/var/tmp/claude-$USER";

    # Managed settings: ~/.claude/settings.json has to stay writable for Claude, hooks from both are merged
    environment.etc."claude-code/managed-settings.json".text = builtins.toJSON {
      hooks.SessionStart = [
        {
          matcher = "clear";
          hooks = [
            {
              type = "command";
              command = "~/.claude/skills/occupy/occupy.py session-start";
            }
          ];
        }
      ];
    };

    environment.systemPackages = with pkgs; [
      claude-code
      rtk
      code2prompt
      diffutils
      gawk
      gh
      gnused
      patch
      patchutils
      ripgrep
      socat # dsh-tui's inject sockets
      fd
      yj
      yq
      yaClient
      yaTui
    ];

    home-manager.users = lib.mapAttrs (
      name: account:
      { config, lib, ... }:
      let
        chatgpt = cfg.agent.chatgpt && name == cfg.username;
        # machine-local, unmanaged tail of the ChatGPT desktop prompt; stitched in by reference so
        # it stays writable and out of the repo
        codexLocal = "${config.home.homeDirectory}/.codex/LOCAL.md";
      in
      {
        imports = [ inputs.agent-skills.homeManagerModules.default ];

        home.sessionVariables = lib.mkMerge [
          {
            # for user services, which get no /etc/set-environment
            CLAUDE_CODE_TMPDIR = "/var/tmp/claude-${name}";
          }
          (lib.mkIf account.agent.skipPermissions {
            CLAUDE_CODE_EVEN_MORE_DANGEROUSLY_SKIP_PERMISSIONS = "1";
          })
        ];

        programs.agent-skills = {
          enable = true;
          sources = {
            gh-stack = {
              path = inputs.gh-stack;
              subdir = "skills";
            };
            # herdr's own input, so the skill matches the installed binary
            herdr = {
              path = inputs.herdr;
              subdir = "skills";
            };
          };
          skills.enable = [
            "gh-stack"
            "herdr"
          ];
          # `link` adds per-skill entries, leaving linkTree and unmanaged skills alone
          targets = {
            claude = {
              enable = true;
              dest = ".claude/skills";
              structure = "link";
            };
            # ChatGPT desktop is the Codex app and reads ~/.codex
            codex = {
              enable = chatgpt;
              dest = ".codex/skills";
              structure = "link";
            };
            # shared root, read by dsh
            agents = {
              enable = true;
              dest = ".agents/skills";
              structure = "link";
            };
          };
        };

        home.file =
          linkTree ".claude/skills" (rootPath + "/agents/skills")
          // linkTree ".claude" (rootPath + "/agents/claude")
          // linkTree ".agents/skills" (rootPath + "/agents/skills")
          // {
            ".claude/CLAUDE.md".text = stitch [
              "${prompts}/PRELUDE.md"
              "${prompts}/CLAUDE.md"
            ];
            # dsh's user-global prompt; ~/.agents/AGENTS.md would risk ChatGPT desktop loading it too
            ".dsh/AGENTS.md".text = stitch [
              "${prompts}/PRELUDE.md"
              "${output-styles}/brief.md"
            ];
          }
          // lib.optionalAttrs chatgpt (
            linkTree ".codex/skills" (rootPath + "/agents/skills")
            // {
              ".codex/AGENTS.md".text =
                stitch [
                  "${prompts}/PRELUDE.md"
                  "${output-styles}/brief.md"
                ]
                + "\n@${codexLocal}\n";
            }
          );

        # keep the import above from dangling on a machine that has no local notes yet
        home.activation.codexLocalPrompt = lib.mkIf chatgpt (
          lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            [ -e ${codexLocal} ] || run touch ${codexLocal}
          ''
        );
      }
    ) accounts;
  };
}
