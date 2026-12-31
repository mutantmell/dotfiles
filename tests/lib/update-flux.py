"""Exercise real embedded metadata and release rotation without registry access."""
import json
import sys
from pathlib import Path
from unittest.mock import patch

import update_flux as app

layout = Path(sys.argv[1])
before = app.PINS.read_text()
pins = json.loads(before)
current = pins["current"]
manifest = current["operator"]["digest"]
selection = current["controllerDigests"]
assert app.embedded(layout, manifest, current["distribution"], selection) == (current["operator"]["layer"], selection)
try:
    app.embedded(layout, manifest, "0.0.0", selection)
except ValueError as exc:
    assert "lacks data/flux-images/v0.0.0" in str(exc)
else:
    raise AssertionError("Accepted missing distribution")

Path("policy.json").touch()
args = ["update-flux", "--policy", "policy.json", "--operator", pins["previous"]["chart"]["version"]]
with patch.object(sys, "argv", args), patch.object(app, "resolve", return_value=pins["previous"]) as fetch:
    app.main()
    assert app.PINS.read_text() == before
    args.append("--write")
    fetch.side_effect = ValueError("interrupted download")
    try:
        app.main()
    except ValueError as exc:
        assert str(exc) == "interrupted download"
    assert app.PINS.read_text() == before
    fetch.side_effect = None
    app.main()
    assert json.loads(app.PINS.read_text()) == {"current": pins["previous"], "previous": current}
    app.main()
    assert json.loads(app.PINS.read_text())["previous"] == current
