# The Operator owns the controllers. Verified Git synchronization follows in #206.
{pkgs, ...}: {
  imports = [(import ../../../kubernetes {inherit pkgs;}).bootstrapModule];
}
