"""Cross-check the local and distribution packages without network or hardware."""

import json
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "add-ons/toodle_do"
INTEGRATION = ROOT / "custom_components/toodle_do"


def test_manifests():
    manifest = json.loads((INTEGRATION / "manifest.json").read_text())
    assert manifest["domain"] == INTEGRATION.name
    assert manifest["config_flow"]
    assert json.loads((ROOT / "hacs.json").read_text())["name"] == manifest["name"]
    assert (
        yaml.safe_load((ROOT / "repository.yaml").read_text())["url"] in manifest["documentation"]
    )
    translations = json.loads((INTEGRATION / "translations/en.json").read_text())
    services = yaml.safe_load((INTEGRATION / "services.yaml").read_text())
    assert services.keys() == translations["services"].keys()


def test_local_app_build_context(tmp_path):
    target = tmp_path / "toodle_do"
    subprocess.run([sys.executable, ROOT / "add-ons/stage_local.py", target], check=True)
    config = yaml.safe_load((target / "config.yaml").read_text())
    assert config["arch"] == ["amd64", "aarch64"]
    assert config["backup"] == "cold"
    assert config["schema"]["token"] == "password" and "token" not in config["options"]
    assert "image" not in config and not config.get("ports")
    dockerfile = (target / "Dockerfile").read_text()
    assert "ghcr.io/jaburges/toodle-do" not in dockerfile
    assert "COPY run.py" in dockerfile
    assert (target / "toodle/main.py").is_file()
    assert (target / "toodle/icon.png").read_bytes().startswith(b"\x89PNG\r\n\x1a\n")
    assert not list(target.rglob("*.db"))
    assert not list(target.rglob(".venv"))


def test_local_and_registry_templates():
    service = yaml.safe_load((ROOT / "compose.yaml").read_text())["services"]["toodle-do"]
    assert "build" not in service
    assert service["ports"][0].startswith("127.0.0.1:")
    assert service["volumes"] == ["toodle-data:/data"]
    assert "${TOODLE_TOKEN:?" in service["environment"]["TOODLE_TOKEN"]
    template = ET.parse(ROOT / "unraid/toodle-do.xml")
    image = template.findtext("Repository")
    assert image == "ghcr.io/jaburges/toodle-do:latest"
    assert service["image"] == "${TOODLE_IMAGE:-" + image + "}"
    assert image in (APP / "Dockerfile").read_text()
    assert "127.0.0.1:8765:8765" in template.findtext("ExtraParams")
    assert template.findtext("Icon") == "http://127.0.0.1:8765/icon.png"
    assert template.findtext("Privileged") == "false"
    assert template.findtext("Overview") and template.findtext("ReadMe")
    assert template.find("Config[@Target='TOODLE_MCP_HOSTS']") is not None
    assert template.find("Config[@Target='/data']").get("Mode") == "rw"
    token = template.find("Config[@Target='TOODLE_TOKEN']")
    assert token.get("Mask") == "true" and not token.text
    assert template.findtext("Config[@Target='TOODLE_DB']") == service["environment"]["TOODLE_DB"]
