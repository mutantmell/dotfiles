# Host and guests are evaluated separately. Stage these together per VLAN.
let
  enabled = [50 21 11];
  migrated = vlan: builtins.elem vlan enabled;
in {
  inherit migrated;
  management =
    if migrated 11
    then "mgmt11"
    else "br11";
  edith =
    if migrated 21
    then {
      parent = "enp88s0.21";
      nictype = "macvlan";
    }
    else {
      parent = "br21";
      nictype = "bridged";
    };
  interface = vlan:
    if migrated vlan
    then {
      type = "macvtap";
      macvtap.link = "enp88s0.${toString vlan}";
      macvtap.mode = "bridge";
    }
    else {type = "tap";};
}
