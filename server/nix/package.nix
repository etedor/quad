{
  lib,
  pkgs,
  python3Packages,
}:

let
  ttvlolPlugin = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/2bc4/streamlink-ttvlol/b219e2ae55048186f7191bfd1ea56df162782ed4/twitch.py";
    hash = "sha256-6Yx1FCqLIsbSTf3krsMgUNKnl0Rm5evqTEmdVGEcl9M=";
  };
in

python3Packages.buildPythonApplication {
  pname = "quadlink";
  version = "2026.05.0";

  # a copy of server/ alone: the repo's other areas don't change this derivation
  src = builtins.path {
    path = ../.;
    name = "quadlink-src";
  };
  format = "pyproject";

  propagatedBuildInputs =
    (with python3Packages; [
      aiohttp
      httpx
      pydantic
      pydantic-settings
      ruamel-yaml
      structlog
    ])
    ++ [ pkgs.streamlink ];

  nativeBuildInputs = with python3Packages; [
    setuptools
    wheel
  ];

  makeWrapperArgs = [
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [ pkgs.ffmpeg-headless ])
  ];

  postInstall = ''
    mkdir -p $out/${python3Packages.python.sitePackages}/quadlink/plugins
    cp ${ttvlolPlugin} $out/${python3Packages.python.sitePackages}/quadlink/plugins/twitch.py
  '';

  doCheck = true;

  # ffmpeg for the relay's real-ffmpeg tests; the ttvlol plugin isn't installed yet at
  # check time, but fetcher.py falls back to streamlink's built-in (mocked in tests) plugin
  nativeCheckInputs =
    (with python3Packages; [
      pytestCheckHook
      pytest-asyncio
      pytest-cov
    ])
    ++ [ pkgs.ffmpeg-headless ];

  disabledTests = [
    # shells out to /bin/ps for RSS; the build sandbox denies that exec
    "test_long_fmp4_run_keeps_the_converter_memory_flat"
  ];

  meta = with lib; {
    description = "Companion to QuadStream for Apple tvOS";
    homepage = "https://github.com/etedor/quadlink";
    license = licenses.mit;
    maintainers = [ ];
    platforms = platforms.linux ++ platforms.darwin;
  };
}
