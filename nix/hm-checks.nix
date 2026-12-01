{ self, pkgs }:
let
  inherit (pkgs) lib;
  inherit (lib) mkOption types;
  package = self.packages.${pkgs.stdenv.hostPlatform.system}.playbook-guard;
  guard = lib.getExe package;
  policyName = "agent-playbook/policy.toml";
  codexName = ".codex/hooks.json";

  # Stub the host options so the checks exercise both presence and absence
  # without making Home Manager or agent-skills-nix a flake input.
  baseOptions = {
    options = {
      assertions = mkOption { default = [ ]; };
      warnings = mkOption { default = [ ]; };
      home.packages = mkOption { default = [ ]; };
      home.file = mkOption { default = { }; };
      xdg.configFile = mkOption { default = { }; };
    };
  };
  claudeOptions.options.programs.claude-code.settings = mkOption {
    inherit (pkgs.formats.json { }) type;
    default = { };
  };
  agentSkillsOptions.options.programs.agent-skills = {
    sources = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            path = mkOption { type = types.path; };
            subdir = mkOption { type = types.str; };
          };
        }
      );
      default = { };
    };
    skills.enableAll = mkOption {
      type = types.either types.bool (types.listOf types.str);
      default = false;
    };
  };

  evaluate =
    extraModules: settings:
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = [
        baseOptions
        self.homeManagerModules.default
        {
          programs.agent-playbook = {
            enable = true;
          }
          // settings;
        }
      ]
      ++ extraModules;
    }).config;

  allow = {
    role = "implementation";
    provider = "<lane>";
    model = "<model>";
    effort = [ "high" ];
    class = "standard";
  };
  valid =
    evaluate
      [
        claudeOptions
        agentSkillsOptions
        { programs.agent-skills.skills.enableAll = [ "another-source" ]; }
      ]
      {
        skills.agentSkills.enable = true;
        policy = {
          allow = [ allow ];
          deny.global = [ "Read" ];
        };
      };
  absent = evaluate [ ] { };
  optOut = evaluate [ claudeOptions agentSkillsOptions ] {
    hooks.claude.enable = false;
    hooks.codex.enable = false;
  };
  missingClaude = evaluate [ ] { hooks.claude.enable = true; };
  missingAgentSkills = evaluate [ ] { skills.agentSkills.enable = true; };
  conflictingPolicy = evaluate [ ] {
    policy.allow = [ allow ];
    policyFile = ../guard/policy.example.toml;
  };
  external = evaluate [ ] {
    policyFile = toString ../guard/policy.example.toml;
    hooks.codex.force = true;
  };
  malformed = evaluate [ ] { policy.allow = [ (allow // { class = "expert"; }) ]; };
  malformedBuild = pkgs.testers.testBuildFailure malformed.xdg.configFile.${policyName}.source;
in
{
  home-manager-module =
    assert valid.home.packages == [ package ];
    assert
      valid.programs.claude-code.settings.hooks.PreToolUse == [
        {
          matcher = "*";
          hooks = [
            {
              type = "command";
              command = guard;
            }
          ];
        }
      ];
    assert builtins.hasContext valid.home.file.${codexName}.text;
    assert
      builtins.fromJSON (builtins.unsafeDiscardStringContext valid.home.file.${codexName}.text) == {
        hooks.PreToolUse = [
          {
            matcher = ".*";
            hooks = [
              {
                type = "command";
                command = guard;
                timeout = 10;
              }
            ];
          }
        ];
      };
    assert !valid.home.file.${codexName}.force && external.home.file.${codexName}.force;
    assert valid.programs.agent-playbook.skills.path == "${self}/skills";
    assert
      valid.programs.agent-skills.sources.agent-playbook == {
        path = self.outPath;
        subdir = "skills";
      };
    assert
      lib.sort builtins.lessThan valid.programs.agent-skills.skills.enableAll == [
        "agent-playbook"
        "another-source"
      ];
    assert !absent.programs ? claude-code && !absent.programs ? agent-skills;
    assert absent.warnings == [ ] && builtins.length missingClaude.warnings == 1;
    assert absent.xdg.configFile == { };
    assert optOut.programs.claude-code.settings == { } && optOut.home.file == { };
    assert optOut.programs.agent-skills.sources == { };
    assert builtins.all (item: item.assertion) valid.assertions;
    assert builtins.any (
      item: !item.assertion && lib.hasInfix "agent-skills-nix" item.message
    ) missingAgentSkills.assertions;
    assert builtins.any (
      item: !item.assertion && lib.hasInfix "not both" item.message
    ) conflictingPolicy.assertions;
    pkgs.runCommand "home-manager-module-check"
      {
        generatedPolicy = valid.xdg.configFile.${policyName}.source;
        externalPolicy = external.xdg.configFile.${policyName}.source;
      }
      ''
        test -s "$generatedPolicy"
        cmp ${../guard/policy.example.toml} "$externalPolicy"
        touch "$out"
      '';

  home-manager-malformed-policy = pkgs.runCommand "home-manager-malformed-policy-check" { } ''
    test "$(cat "${malformedBuild}/testBuildFailure.exit")" = 2
    grep -F 'is malformed: allow entry 1: class:' "${malformedBuild}/testBuildFailure.log"
    touch "$out"
  '';
}
