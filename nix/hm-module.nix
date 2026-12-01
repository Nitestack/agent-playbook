{ self }:
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  cfg = config.programs.agent-playbook;
  toml = pkgs.formats.toml { };
  guard = lib.getExe cfg.package;
  guardHook = {
    type = "command";
    command = guard;
  };
  hasClaude = options ? programs.claude-code.settings;
  hasAgentSkills = options ? programs.agent-skills;
  claudeEnableOption = options.programs.agent-playbook.hooks.claude.enable;
  claudeExplicit = claudeEnableOption.highestPrio < (lib.mkOptionDefault true).priority;
  policyFile = cfg.policyFile;
  policySource =
    if policyFile == null then
      toml.generate "agent-playbook-policy.toml" cfg.policy
    else if builtins.isString policyFile && !builtins.hasContext policyFile then
      # Treat a plain absolute string as a source path, not a runtime path.
      /. + policyFile
    else
      policyFile;
  validatedPolicy = pkgs.runCommand "policy.toml" { PLAYBOOK_POLICY = policySource; } ''
    if [ ! -f "$PLAYBOOK_POLICY" ]; then
      echo "Expected a policy file at $PLAYBOOK_POLICY" >&2
      exit 1
    fi
    status=0
    ${guard} > /dev/null 2> guard-error <<'JSON' || status=$?
    {"tool_name":"Read","tool_input":{}}
    JSON
    # A valid policy can deny the probe, e.g. with a global "*" deny list.
    if [ "$status" -ne 0 ] && {
      [ "$status" -ne 2 ] || ! grep -q '^playbook-guard: Denied by tool policy:' guard-error
    }; then
      cat guard-error >&2
      exit "$status"
    fi
    install -m 444 "$PLAYBOOK_POLICY" "$out"
  '';
in
{
  options.programs.agent-playbook = {
    enable = lib.mkEnableOption "the agent-playbook guard";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.playbook-guard;
      defaultText = lib.literalExpression "agent-playbook.packages.\${pkgs.stdenv.hostPlatform.system}.playbook-guard";
      description = "The guard package to install, register in hooks, and use for policy validation.";
    };

    policy = lib.mkOption {
      type = lib.types.attrsOf toml.type;
      default = { };
      description = "The guard policy, generated as read-only TOML. An empty set installs no policy.";
    };

    policyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to an existing TOML policy, copied into the store. Use instead of policy.";
    };

    hooks.claude.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Register the guard with Home Manager's Claude Code module when available.";
    };

    hooks.codex = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Register the guard in Codex's hooks.json.";
      };
      force = lib.mkEnableOption "replacing an unmanaged Codex hooks.json during activation";
    };

    skills = {
      path = lib.mkOption {
        type = lib.types.pathInStore;
        readOnly = true;
        default = "${self}/skills";
        defaultText = lib.literalExpression "\"\${agent-playbook}/skills\"";
        description = "Store path to the Markdown skills.";
      };
      agentSkills.enable = lib.mkEnableOption "selecting these skills through agent-skills-nix";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home.packages = [ cfg.package ];
        assertions = [
          {
            assertion = cfg.policy == { } || cfg.policyFile == null;
            message = "Set either programs.agent-playbook.policy or programs.agent-playbook.policyFile, not both.";
          }
          {
            assertion = !cfg.skills.agentSkills.enable || hasAgentSkills;
            message = "programs.agent-playbook.skills.agentSkills.enable requires importing the agent-skills-nix Home Manager module.";
          }
        ];
        warnings =
          lib.optional (cfg.hooks.claude.enable && claudeExplicit && !hasClaude)
            "programs.agent-playbook.hooks.claude.enable has no effect without Home Manager's programs.claude-code.settings option.";
      }
      (lib.mkIf (cfg.policy != { } || cfg.policyFile != null) {
        xdg.configFile."agent-playbook/policy.toml".source = validatedPolicy;
      })
      (lib.optionalAttrs hasClaude (
        lib.mkIf cfg.hooks.claude.enable {
          programs.claude-code.settings.hooks.PreToolUse = [
            {
              matcher = "*";
              hooks = [ guardHook ];
            }
          ];
        }
      ))
      (lib.mkIf cfg.hooks.codex.enable {
        home.file.".codex/hooks.json" = {
          inherit (cfg.hooks.codex) force;
          text = builtins.toJSON {
            hooks.PreToolUse = [
              {
                matcher = ".*";
                hooks = [ (guardHook // { timeout = 10; }) ];
              }
            ];
          };
        };
      })
      (lib.optionalAttrs hasAgentSkills (
        lib.mkIf cfg.skills.agentSkills.enable {
          programs.agent-skills = {
            sources.agent-playbook = {
              path = self.outPath;
              subdir = "skills";
            };
            skills.enableAll = [ "agent-playbook" ];
          };
        }
      ))
    ]
  );
}
