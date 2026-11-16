{
  description = "quickjs-ng (qjs + qjsc) as a single self-contained binary";

  nixConfig = {
    extra-substituters = [ "https://unpins.cachix.org" ];
    extra-trusted-public-keys = [ "unpins.cachix.org-1:DDaShjbZ8VvcqxeTcAU3kV9vxZQBlyb7V/uLBHfTynI=" ];
  };

  inputs.unpins-lib.url = "github:unpins/nix-lib";

  # qjs (the interpreter, with the REPL bytecode embedded) + qjsc (the bytecode
  # compiler) folded into one multicall binary at $out/bin/quickjs-ng (named
  # after the package, as the action-build gate requires), with `qjs` and `qjsc`
  # as argv[0]-dispatch UNPIN_META aliases.
  #
  # Every target builds via the unpin-llvm engine + emits a bitcode multicall
  # module — the standalone self-folds qjs + qjsc into one `quickjs-ng` binary
  # from the captured module.bc. quickjs-ng's CMake links the two exes under
  # their plain names (`qjs_exe` carries OUTPUT_NAME "qjs", `qjsc` builds as
  # `qjsc`), so the link sidecars match the program list with no OUTPUT_NAME
  # postPatch.
  #
  # quickjs-ng is the community-maintained fork of Fabrice Bellard's QuickJS
  # (https://github.com/quickjs-ng/quickjs). nixpkgs pins v0.14.0; we take the
  # upstream tag v0.18.0 so we ship the newest engine.
  #
  # Compared to Bellard's `quickjs`, quickjs-ng is friendlier for a single
  # static binary: the REPL *and* the standalone-loader bytecode ship
  # pre-generated in gen/ (no host-qjsc bootstrap needed), and qjsc carries no
  # baked CONFIG_CC / CONFIG_PREFIX store leak (it only emits C arrays / appends
  # bytecode, never shelling out to a compiler). It needs none of the VFS
  # machinery perl (@INC) / python (stdlib zip) require — the stdlib is C.
  outputs = { self, unpins-lib }:
    let
      ulib = unpins-lib.lib;

      # Tag tarballs are content-stable, so a plain fetchTarball is reproducible.
      ngSrc = tag: hash: builtins.fetchTarball {
        url = "https://github.com/quickjs-ng/quickjs/archive/refs/tags/${tag}.tar.gz";
        sha256 = hash;
      };

      # Repoint quickjs-ng at the v0.18.0 tag; the stock CMake build is kept.
      retarget = drv: drv.overrideAttrs (old: {
        version = "0.18.0";
        src = ngSrc "v0.18.0" "15ixvm2cr22r9qqd818i0rxnc1wqmqn8hxcfdxgyjdly7gcw25a1";
        patches = (old.patches or [ ]) ++ [ ./patches/exec-close-range.patch ];
        # 0.18.0 installs qjs.1/qjsc.1; with no `man` output they would follow
        # `bin`, and the man embed reads `out`.
        outputMan = "out";
      });
    in
    ulib.mkStandaloneFlake {
      inherit self;
      name = "quickjs-ng";
      pkgsAttr = "quickjs-ng";
      # A computed marker proves the interpreter runs JS, which a version
      # string does not.
      smoke = [ "--unpin-program=qjs" "-e" "console.log('quickjs-ng ' + 6 * 7)" ];
      smokePattern = "quickjs-ng 42";

      # Build via the unpin-llvm engine + emit a bitcode multicall module. Pure C
      # — no requires.cxx. `qjs` and `qjsc` are the two real linked binaries;
      # `quickjs-ng` is the package/fold name, not a program, so a bare
      # invocation lists them.
      engine = "unpin-llvm";
      multicall = {
        windows = true;
        programs = [
          { name = "qjs"; }
          { name = "qjsc"; }
        ];
      };
      # The in-tree suite (tests/*.js via run-test262, plus the C API test).
      # run-test262 exits 0 on failures in local mode, so read its summary.
      build = pkgs: (retarget pkgs.pkgsStatic.quickjs-ng).overrideAttrs (_o: {
        doCheck = pkgs.stdenv.buildPlatform.canExecute pkgs.stdenv.hostPlatform;
        checkPhase = ''
          runHook preCheck
          ./api-test
          (cd .. && "$OLDPWD/run-test262" -c tests.conf) 2>&1 | tee run-test262.log
          grep -q '^Result: 0/' run-test262.log
          runHook postCheck
        '';
      });
      windowsBuild = pkgs:
        let cross = ulib.mingwStaticCross pkgs; in
        # quickjs-ng includes <pthread.h> and links -lpthread (worker threads,
        # JS atomics) on every platform; mingw needs winpthreads for the header
        # + static lib (same as aom/vim's windows builds).
        (retarget cross.quickjs-ng).overrideAttrs (o: {
          buildInputs = (o.buildInputs or [ ]) ++ [ cross.windows.pthreads ];
        });
    };
}
