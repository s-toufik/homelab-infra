from collections.abc import Awaitable, Callable
from typing import Any

ANSWERED_BY = "agent_answered_by"
Emitter = Callable[[dict[str, Any]], Awaitable[None]]


class Filter:
    async def stream(
        self, event: dict[str, Any], __event_emitter__: Emitter | None = None
    ) -> dict[str, Any]:
        models = event.get(ANSWERED_BY)
        if models and __event_emitter__ is not None:
            await __event_emitter__(
                {
                    "type": "status",
                    "data": {
                        "description": f"Answered by {', '.join(models)}",
                        "done": True,
                    },
                }
            )
        return event
