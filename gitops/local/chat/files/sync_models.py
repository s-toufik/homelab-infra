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
        self._api = f"{url.rstrip('/')}/api/v1"
        self._headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        }

    def find(self, path: str) -> dict[str, Any] | None:
        try:
            return self.call("GET", path)
        except urllib.error.HTTPError as error:
            if error.code in MISSING:
                return None
            raise

    def call(self, method: str, path: str, body: dict[str, Any] | None = None) -> Any:
        request = urllib.request.Request(
            self._api + path,
            method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers=self._headers,
        )
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.load(response)


class AgentModels:
    def __init__(self, open_webui: OpenWebUi) -> None:
        self._open_webui = open_webui

    def model(self, model_id: str) -> dict[str, Any] | None:
        return self._open_webui.find(f"/models/model?id={urllib.parse.quote(model_id)}")

    def save(self, form: dict[str, Any], exists: bool) -> None:
        self._open_webui.call(
            "POST", "/models/model/update" if exists else "/models/create", form
        )


class ChatFilter:
    def __init__(self, spec: dict[str, str], content: str) -> None:
        if not spec["id"].isidentifier():
            raise ValueError(f"A filter id is a Python identifier: {spec['id']!r}")
        self.id = spec["id"]
        self._spec = spec
        self._content = content

    def form(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "name": self._spec["name"],
            "content": self._content,
            "meta": {"description": self._spec["description"]},
        }


class ChatFilters:
    def __init__(self, open_webui: OpenWebUi) -> None:
        self._open_webui = open_webui

    def install(self, chat_filter: ChatFilter) -> str:
        path = f"/functions/id/{chat_filter.id}"
        existing = self._open_webui.find(path)
        saved = self._open_webui.call(
            "POST",
            f"{path}/update" if existing else "/functions/create",
            chat_filter.form(),
        )
        if not saved.get("is_active"):
            self._open_webui.call("POST", f"{path}/toggle")
        return "updated" if existing else "created"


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
    agent: dict[str, str],
    existing: dict[str, Any] | None,
    controls: dict[str, Any],
    filter_ids: list[str],
) -> dict[str, Any]:
    base = existing or {}
    meta = base.get("meta") or {}
    attached = list(dict.fromkeys([*(meta.get("filterIds") or []), *filter_ids]))
    return {
        "id": agent["id"],
        "base_model_id": None,
        "name": agent["name"],
        "meta": {**meta, "description": agent["description"], "filterIds": attached},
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
    filters = [
        ChatFilter(spec, (CONFIG / spec["source"]).read_text())
        for spec in json.loads((CONFIG / "filters.json").read_text())
    ]
    chat_filters = ChatFilters(open_webui)
    for chat_filter in filters:
        print(f"{chat_filter.id}: {chat_filters.install(chat_filter)}")
    models = AgentModels(open_webui)
    filter_ids = [chat_filter.id for chat_filter in filters]
    for agent in json.loads((CONFIG / "agents.json").read_text()):
        existing = models.model(agent["id"])
        models.save(
            agent_form(agent, existing, controls, filter_ids),
            exists=existing is not None,
        )
        print(f"{agent['id']}: {'updated' if existing else 'created'}")


if __name__ == "__main__":
    main()
