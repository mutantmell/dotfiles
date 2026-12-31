# Woodpecker expands these public image references when compiling a workflow.
# Use the same clone image for the default, credential trust and explicit steps.
{
  pkgs,
  images,
}:
pkgs.runCommand "woodpecker-images.env" {} ''
  clone=$(cat ${images.pluginGitInternalCa.reference})
  build=$(cat ${images.dotfilesCiNix.reference})
  [[ $clone =~ ^localhost:5000/woodpecker-plugin-git@sha256:[0-9a-f]{64}$ ]] || exit 1
  [[ $build =~ ^localhost:5000/dotfiles-ci-nix@sha256:[0-9a-f]{64}$ ]] || exit 1
  {
    echo "WOODPECKER_DEFAULT_CLONE_PLUGIN=$clone"
    echo "WOODPECKER_PLUGINS_TRUSTED_CLONE=$clone,plugin-git"
    echo "WOODPECKER_ENVIRONMENT=EREBONIA_CLONE_IMAGE:$clone,EREBONIA_BUILD_IMAGE:$build"
  } > "$out"
''
