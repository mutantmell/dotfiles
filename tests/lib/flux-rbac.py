def check_controller_binding(binding: dict, controllers: set[str]) -> None:
    assert binding["roleRef"] == {
        "apiGroup": "rbac.authorization.k8s.io",
        "kind": "ClusterRole",
        "name": "crd-controller-flux-system",
    }, binding["roleRef"]
    expected = [
        {"kind": "ServiceAccount", "namespace": "flux-system", "name": name}
        for name in sorted(controllers)
    ]
    subjects = binding["subjects"]
    assert sorted(subjects, key=lambda subject: subject["name"]) == expected, subjects
