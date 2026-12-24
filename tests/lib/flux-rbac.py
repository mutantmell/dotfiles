def check_controller_binding(binding: dict, controllers: set[str]) -> None:
    expected = [
        {"kind": "ServiceAccount", "namespace": "flux-system", "name": name}
        for name in sorted(controllers)
    ]
    subjects = binding["subjects"]
    assert sorted(subjects, key=lambda subject: subject["name"]) == expected, subjects
