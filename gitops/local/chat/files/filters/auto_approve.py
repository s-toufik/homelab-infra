from typing import Any

AUTO_APPROVE = "agent_auto_approve"
ICON = "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0ibm9uZSIgc3Ryb2tlPSIjODg4ODg4IiBzdHJva2Utd2lkdGg9IjEuOCI+PHBhdGggc3Ryb2tlLWxpbmVjYXA9InJvdW5kIiBzdHJva2UtbGluZWpvaW49InJvdW5kIiBkPSJNOSAxMi43NSAxMS4yNSAxNSAxNSA5Ljc1TTIxIDEyYTkgOSAwIDEgMS0xOCAwIDkgOSAwIDAgMSAxOCAwWiIvPjwvc3ZnPg=="


class Filter:
    def __init__(self) -> None:
        self.toggle = True
        self.icon = ICON

    async def inlet(self, body: dict[str, Any]) -> dict[str, Any]:
        return {**body, AUTO_APPROVE: True}
