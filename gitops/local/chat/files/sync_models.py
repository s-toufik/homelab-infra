import json
import os
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

CONFIG = Path("/config")
PUBLIC_READ = [{"principal_type": "user", "principal_id": "*", "permission": "read"}]
MISSING = frozenset({401, 404})


class OpenWebUi:
    def __init__(self, url: str, api_key: str) -> None:
        self._models = f"{url.rstrip('/')}/api/v1/models"
        self._headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        }

    def model(self, model_id: str) -> dict[str, Any] | None:
        try:
            return self._call("GET", f"/model?id={urllib.parse.quote(model_id)}")
        except urllib.error.HTTPError as error:
            if error.code in MISSING:
                return None
            raise

    def save(self, form: dict[str, Any], exists: bool) -> None:
        self._call("POST", "/model/update" if exists else "/create", form)

    def _call(self, method: str, path: str, body: dict[str, Any] | None = None) -> Any:
        request = urllib.request.Request(
            self._models + path,
            method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers=self._headers,
        )
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.load(response)


class ModelMenu:
    def __init__(self, menu: dict[str, Any]) -> None:
        self._menu = menu

    def controls(self) -> dict[str, Any]:
        options = {
            option["key"]: {
                "label": option["label"],
                "params": {self._menu["param"]: option["model"]},
            }
            for option in self._menu["options"]
        }
        control = {
            "label": self._menu["label"],
            "description": self._menu["description"],
            "default": self._menu["default"],
            "options": options,
        }
        return {self._menu["control"]: control}


def agent_form(
    agent: dict[str, str], existing: dict[str, Any] | None, controls: dict[str, Any]
) -> dict[str, Any]:
    base = existing or {}
    return {
        "id": agent["id"],
        "base_model_id": None,
        "name": agent["name"],
        "meta": {**(base.get("meta") or {}), "description": agent["description"]},
        "params": {**(base.get("params") or {}), "model_controls": controls},
        "access_grants": PUBLIC_READ,
        "is_active": base.get("is_active", True),
    }


def main() -> None:
    open_webui = OpenWebUi(
        os.environ["OPEN_WEBUI_URL"], os.environ["OPEN_WEBUI_API_KEY"]
    )
    controls = ModelMenu(json.loads((CONFIG / "menu.json").read_text())).controls()
    for agent in json.loads((CONFIG / "agents.json").read_text()):
        existing = open_webui.model(agent["id"])
        open_webui.save(
            agent_form(agent, existing, controls), exists=existing is not None
        )
        print(f"{agent['id']}: {'updated' if existing else 'created'}")


if __name__ == "__main__":
    main()
