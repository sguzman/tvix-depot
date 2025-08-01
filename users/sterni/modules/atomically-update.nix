# SPDX-FileCopyrightText: Copyright © 2025 sterni <sternenseemann@systemli.org>
# SPDX-License-Identifier: MIT
#
# atomically-update allows describing creation and update of certain files and
# directories using a user supplied program via a systemd oneshot service. This
# is intended to fill a gap between files described by derivations and tied to
# the NixOS system deployment and full-on application state. It aims to be both
# generic and simple. Use cases include generating a report based on some impure
# (e.g. network) resource, running a static site generator etc.
#
# - The generated file or directory is created/updated atomically. This does
#   not need special support from the generating program. It writes the file
#   or directory to a temporary location (atomically or not). The wrapping
#   service takes care of updating target location atomically.
#
# - The resulting file or directory is saved in a systemd.exec(5) StateDirectory
#   which allows for the use of e.g. systemctl(1) clean. The apparent location
#   of the file or directory is exposed via the read-only location option.
#
# - By default, the updating service is only invoked on system activation.
#   The user is free to configure any additional activation mechanism like
#   systemd.timer(5). The service name is exposed as the read-only serviceName
#   option for this purpose. (This can also be used to change the configuration
#   of the service itself.)
#
# - Find known issues / limitations by searching for TODO in this file.
#
# Changes
#
# 2. Allow user supplied program to write to stdout instead of a temporary file.
# 1. Allow configuring the user/group to run as.
# 0. Initial Version
#
{ lib, config, options, pkgs, depot, ... }:

# TODO(sterni): allow exec to read previous version of the file or directory

let
  cfg = config.services.depot.atomically-update;

  # TODO(sterni): this currently creates two derivations, maybe something that can be fixed upstream
  checkedScript = pkgs.writers.makeScriptWriter {
    interpreter = pkgs.runtimeShell;
    # Nixpkgs happily assumes runtimeShell is bash, but we don't have to
    check = "${lib.getExe pkgs.shellcheck} -s sh";
  };

  # $exec should create $name in $staging_dir (the path to which is passed
  # as argv[1]). We do not care whether it is a file or a directory.
  atomically-update-from-path = checkedScript "atomically-update-from-path" ''
    set -eu

    exec="$1"
    name="$2"
    readonly exec name

    # This doubles as a sanity check that we don't have the arguments mixed up
    printf 'Updating %s using %s\n' "$name" "$(command -v "$exec")" >&2

    staging_dir="$(mktemp -d)"
    readonly staging_dir

    # cleanup is not guaranteed, in the worst case systemd should take
    # care of it eventually, see Note [tmp dirs in atomically-update].
    cleanup() {
      rm -r "$staging_dir"
    }
    trap cleanup EXIT

    "$exec" "$staging_dir/$name"

    # TODO(sterni): add support for directories
    if test -d "$staging_dir/$name"; then
      echo "atomically-update doesn't support directories yet" >&2
      exit 1
    fi

    # Note that $STATE_DIRECTORY/$name may appear to differ from
    # cfg.<name>.location in case of DynamicUser=true, see systemd.exec(5).
    mv "$staging_dir/$name" "$STATE_DIRECTORY/$name"
  '';

  atomically-update-from-stdout = checkedScript "atomically-update-from-stdout" ''
    set -eu

    exec="$1"
    name="$2"

    # This doubles as a sanity check that we don't have the arguments mixed up
    printf 'Updating %s from stdout of %s\n' "$name" "$(command -v "$exec")" >&2

    "$exec" | ${lib.getExe depot.third_party.spit} "$STATE_DIRECTORY/$name"
  '';
in

{
  options = {
    services.depot.atomically-update = lib.mkOption {
      description = ''
        Configuration of files or directories to atomically create and update
        based on the output of a user supplied program.
      '';
      default = { };
      type = lib.types.attrsOf (lib.types.submodule (
        submoduleArgs:
        let
          name = lib.last submoduleArgs._prefix;
        in
        {
          options = {
            enable = lib.mkOption {
              type = lib.types.bool;
              description = ''
                Whether to enable the service that atomically updates ${name}.
              '';
              # since the entry has to be created explicitly, default = false doesn't make sense
              default = true;
              example = false;
            };
            exec.path = lib.mkOption {
              type = lib.types.either lib.types.package lib.types.path;
              description = ''
                Program atomically-update should execute to produce the target
                file or directory. This needs to either be a path to an
                executable or a derivation whose output is an executable file.

                How the program is called depends on
                {option}`services.atomically-update.${name}.exec.output`.
              '';
              example = lib.literalExpression ''
                # Assumes services.atomically-update.${name}.exec.output == "path"
                writeShellScript "hello" '''
                  echo "hello" > "$1"
                ''''';
            };
            exec.output = lib.mkOption {
              type = lib.types.enum [
                "path"
                "stdout"
              ];
              description = ''
                Where {option}`services.atomically-update.${name}.exec.path`
                writes its output to.

                 - If `path`, the user supplied program is called with a path as
                   its first argument. The program should create its output file
                   or directory at the location it points to.

                 - If `stdout`, atomically-update calls the program without any
                   arguments and writes its stdout to the target which is
                   implied to be a file. Note that the target file will always
                   be truncated and overwritten – even if the generating process
                   returns with a non-zero exit code.
              '';
              # TODO(sterni): is there a good way to avoid truncation?
              example = "path";
            };
            # TODO(sterni): file/dir perms
            user = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              description = ''
                Name of the user to run {option}`exec` and perform the update
                (or creation) as. If `null`, systemd's `DynamicUser` feature
                is used, see {manpage}`systemd.exec(5)`.
              '';
              default = null;
            };
            group = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              description = ''
                Name of the group to use for running {option}`exec` and
                performing the update (or creation). If `null`, systemd's
                `DynamicUser` feature is used, see {manpage}`systemd.exec(5)`.
              '';
              default = null;
            };
            location = lib.mkOption {
              type = lib.types.path;
              description = ''
                This read-only option exposes the location the target file or
                directory will be created at. This can be reused in other parts
                of the configuration e.g. as an alias target in the nginx
                configuration.
              '';
              readOnly = true;
              default = "/var/lib/${submoduleArgs.config.serviceName}/${name}";
            };
            serviceName = lib.mkOption {
              type = lib.types.str;
              description = ''
                This read-only option exposes the name of the systemd oneshot
                service which creates and updates the target file or directory.
                This can be used to e.g. create systemd timers that regularly
                invoke the atomically-update service.

                This can also be used to override/amend the service configuration
                via {option}`systemd.services`, but this may (silently) break
                in future versions of the module.
              '';
              readOnly = true;
              default = "atomically-update-${name}";
            };
          };
        }
      )
      );
    };
  };

  config = lib.mkIf (lib.any (lib.getAttr "enable") (lib.attrValues cfg)) {
    assertions = [
      {
        assertion = lib.all (name: name != "") (lib.attrNames cfg);
        message = "services.atomically-update.\"\" = { … } is disallowed";
      }
    ];

    systemd.services =
      lib.mapAttrs'
        (
          name:
          { enable
          , exec
          , serviceName
          , user
          , group
          , ...
          }:
          {
            name = serviceName;
            value = {
              description = "Atomically update ${name}";
              inherit enable;
              wantedBy = [ "multi-user.target" ];

              serviceConfig = lib.mkMerge [
                (lib.mapAttrs (_: lib.mkDefault) {
                  Restart = "no";
                  RemainAfterExit = "no";
                })

                {
                  Type = "oneshot";
                  PrivateTmp = true;
                  StateDirectory = serviceName;
                  ExecStart =
                    {
                      stdout = "${atomically-update-from-stdout}";
                      path = "${atomically-update-from-path}";
                    }.${exec.output}
                    # This is suboptimal, but there doesn't seem to be a systemd
                    # specific escaping function
                    + " "
                    + lib.escapeShellArgs [
                      "${exec.path}"
                      name
                    ];
                }

                (lib.mkIf (user != null) { User = user; })
                (lib.mkIf (group != null) { Group = group; })
                (lib.mkIf (user == null) {
                  # Don't run as root
                  DynamicUser = true;
                })
              ];
            };
          }
        )
        cfg;
  };
}

/*
  Note [tmp dirs in atomically-update]
  ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

  TODO(sterni): flock(1) our temporary directory?

  This note will be written in the future.

  See also: https://systemd.io/TEMPORARY_DIRECTORIES/

*/
