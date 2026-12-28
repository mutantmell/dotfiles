# Device counts are whole numbers. Kubernetes serializes quantities such as
# 1000 as "1k". We only need the sign of the canonical quantity.
any(.items[]; (.status.allocatable[$resource] // "0") |
  test("^[1-9][0-9]*([kMGTPE]|[KMGTPE]i|[eE][+]?[0-9]+)?$"))
