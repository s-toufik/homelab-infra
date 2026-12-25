import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

CONFIG = Path("/config")
PUBLIC_READ = [{"principal_type": "user", "principal_id": "*", "permission": "read"}]
MISSING = frozenset({401, 404})
CHAT = "chat"
NOT_A_KEY = re.compile(r"[^a-zA-Z0-9_-]")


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


class LlmGateway:
    def __init__(self, url: str, api_key: str) -> None:
        self._info = f"{url.rstrip('/')}/model/info"
        self._headers = {"Authorization": f"Bearer {api_key}"}

    def chat_models(self) -> list[str]:
        request = urllib.request.Request(self._info, headers=self._headers)
        with urllib.request.urlopen(request, timeout=30) as response:
            deployments = json.load(response)["data"]
        names: list[str] = []
        for deployment in deployments:
            name = deployment["model_name"]
            mode = (deployment.get("model_info") or {}).get("mode")
            if mode == CHAT and name not in names:
                names.append(name)
        return names


class ModelMenu:
    def __init__(self, control: str, menu: dict[str, Any], models: list[str]) -> None:
        if not models:
            raise ValueError("The LLM gateway serves no chat model")
        self._control = control
        self._menu = menu
        self._models = models

    def controls(self) -> dict[str, Any]:
        options = {
            option_key(model): {
                "label": model,
                "params": {self._menu["param"]: model},
            }
            for model in self._models
        }
        if len(options) != len(self._models):
            raise ValueError(f"Two models share a menu key: {self._models}")
        control = {
            "label": self._menu["label"],
            "default": option_key(self._models[0]),
            "options": options,
        }
        return {self._control: control}


class ThinkingMenu:
    def __init__(self, control: str, menu: dict[str, Any]) -> None:
        values = [level["value"] for level in menu["levels"]]
        if menu["default"] not in values:
            raise ValueError(f"The default thinking {menu['default']!r} is not a level")
        self._control = control
        self._menu = menu

    def controls(self) -> dict[str, Any]:
        options = {
            option_key(level["value"]): {
                "label": level["label"],
                "params": {self._menu["param"]: level["value"]},
            }
            for level in self._menu["levels"]
        }
        control = {
            "label": self._menu["label"],
            "default": option_key(self._menu["default"]),
            "options": options,
        }
        return {self._control: control}


def option_key(model: str) -> str:
    return NOT_A_KEY.sub("-", model)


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
    gateway = LlmGateway(
        os.environ["LLM_GATEWAY_URL"], os.environ["LLM_GATEWAY_API_KEY"]
    )
    menus = json.loads((CONFIG / "menus.json").read_text())
    controls = {
        **ModelMenu("model", menus["model"], gateway.chat_models()).controls(),
        **ThinkingMenu("thinking", menus["thinking"]).controls(),
    }
    for agent in json.loads((CONFIG / "agents.json").read_text()):
        existing = open_webui.model(agent["id"])
        open_webui.save(
            agent_form(agent, existing, controls), exists=existing is not None
        )
        print(f"{agent['id']}: {'updated' if existing else 'created'}")


if __name__ == "__main__":
    main()
