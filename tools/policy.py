import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any

TRAILING_COMMA = re.compile(r",(\s*[}\]])")
LINE_COMMENT = re.compile(r"^\s*//.*$", re.MULTILINE)


@dataclass(frozen=True)
class Policy:
    tag_owners: dict[str, list[str]]
    grants: list[dict[str, Any]]

    @classmethod
    def load(cls, path: Path) -> "Policy":
        text = TRAILING_COMMA.sub(r"\1", LINE_COMMENT.sub("", path.read_text()))
        document = json.loads(text)
        return cls(
            tag_owners=document.get("tagOwners", {}), grants=document.get("grants", [])
        )

    def unowned_tags(self) -> list[str]:
        used = {
            tag
            for grant in self.grants
            for side in ("src", "dst")
            for tag in grant.get(side, [])
            if tag.startswith("tag:")
        }
        return sorted(used - set(self.tag_owners))


def main() -> None:
    path = Path(sys.argv[1])
    policy = Policy.load(path)
    unowned = policy.unowned_tags()
    if unowned:
        raise SystemExit(f"tags without an owner: {', '.join(unowned)}")
    print(f"{path}: {len(policy.grants)} grants, {len(policy.tag_owners)} tags")


if __name__ == "__main__":
    main()
