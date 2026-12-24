import json
import subprocess
import sys
from dataclasses import dataclass, field
from typing import Any

PROJECTS = ("default", "platform", "apps")
HEADER = ("APP", "PROJECT", "VERSION", "SYNC", "HEALTH", "IMAGES")
DIGEST_LENGTH = 12


@dataclass
class Releases:
    tags: dict[str, dict[str, set[str]]] = field(default_factory=dict)

    def name(self, repository: str, revision: str) -> str:
        if repository not in self.tags:
            self.tags[repository] = self._fetch(repository)
        names = self.tags[repository].get(revision)
        return ", ".join(sorted(names)) if names else revision[:7]

    @staticmethod
    def _fetch(repository: str) -> dict[str, set[str]]:
        listing = subprocess.run(
            ["git", "ls-remote", "--tags", repository],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
        tags: dict[str, set[str]] = {}
        for line in listing.splitlines():
            revision, ref = line.split("\t")
            name = ref.removeprefix("refs/tags/").removesuffix("^{}")
            tags.setdefault(revision, set()).add(name)
        return tags


@dataclass(frozen=True)
class Application:
    name: str
    project: str
    source: dict[str, Any]
    revision: str
    sync: str
    health: str
    images: list[str]

    @classmethod
    def of(cls, item: dict[str, Any]) -> "Application":
        status = item.get("status", {})
        return cls(
            name=item["metadata"]["name"],
            project=item["spec"]["project"],
            source=item["spec"]["source"],
            revision=status.get("sync", {}).get("revision", ""),
            sync=status.get("sync", {}).get("status", "Unknown"),
            health=status.get("health", {}).get("status", "Unknown"),
            images=sorted(status.get("summary", {}).get("images", [])),
        )

    @property
    def order(self) -> tuple[int, str]:
        rank = (
            PROJECTS.index(self.project) if self.project in PROJECTS else len(PROJECTS)
        )
        return rank, self.name

    def version(self, releases: Releases) -> str:
        if not self.revision:
            return "-"
        if "chart" in self.source:
            return self.revision
        return releases.name(self.source["repoURL"], self.revision)

    def row(self, releases: Releases) -> tuple[str, ...]:
        images = ", ".join(_short(image) for image in self.images) or "-"
        return (
            self.name,
            self.project,
            self.version(releases),
            self.sync,
            self.health,
            images,
        )


def _short(image: str) -> str:
    name = image.rsplit("/", 1)[-1]
    if "@sha256:" in name:
        repository, digest = name.split("@sha256:")
        return f"{repository}@{digest[:DIGEST_LENGTH]}"
    return name


def table(rows: list[tuple[str, ...]]) -> str:
    widths = [max(len(row[index]) for row in rows) for index in range(len(HEADER) - 1)]
    return "\n".join(
        "  ".join([*(cell.ljust(width) for cell, width in zip(row, widths)), row[-1]])
        for row in rows
    )


def main() -> None:
    items = json.load(sys.stdin)["items"]
    applications = sorted(
        (Application.of(item) for item in items), key=lambda app: app.order
    )
    releases = Releases()
    print(table([HEADER, *(application.row(releases) for application in applications)]))


if __name__ == "__main__":
    main()
