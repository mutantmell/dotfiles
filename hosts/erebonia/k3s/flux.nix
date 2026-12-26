# The Operator owns the controllers. The host generation will select workload inputs under #365 and #366.
{pkgs, ...}: {
  imports = [(import ../../../kubernetes {inherit pkgs;}).bootstrapModule];
}
