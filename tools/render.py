import argparse
import os
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import yaml

ROOT = Path(__file__).resolve().parent.parent
GITOPS = ROOT / "gitops"
CACHE = ROOT / ".cache"
KUBE_VERSION = "1.37.3"
STAND_IN_VERSION = "0.0.0"
API_VERSIONS = (
    "monitoring.coreos.com/v1",
    "external-secrets.io/v1",
    "generators.external-secrets.io/v1alpha1",
    "postgresql.cnpg.io/v1",
    "barmancloud.cnpg.io/v1",
    "kafka.strimzi.io/v1",
    "cert-manager.io/v1",
    "tailscale.com/v1alpha1",
    "argoproj.io/v1alpha1",
)


class ManifestLoader(yaml.SafeLoader):
    pass


ManifestLoader.add_constructor(
    "tag:yaml.org,2002:value", yaml.SafeLoader.construct_scalar
)


class ManifestDumper(yaml.SafeDumper):
    def ignore_aliases(self, data: Any) -> bool:
        return True

    def represent_text(self, data: str) -> yaml.ScalarNode:
        return self.represent_scalar(
            "tag:yaml.org,2002:str", data, style="|" if "\n" in data else None
        )


ManifestDumper.add_representer(str, ManifestDumper.represent_text)


def portable(rendered: str) -> str:
    return yaml.dump_all(
        [
            document
            for document in yaml.load_all(rendered, Loader=ManifestLoader)
            if document
        ],
        Dumper=ManifestDumper,
        sort_keys=False,
        explicit_start=True,
        width=1_000_000,
    )


@dataclass(frozen=True)
class Application:
    name: str
    cluster: str
    namespace: str
    source: dict[str, Any]

    @classmethod
    def from_manifest(cls, manifest: dict[str, Any]) -> "Application":
        spec = manifest["spec"]
        return cls(
            name=manifest["metadata"]["name"],
            cluster=spec["destination"]["name"],
            namespace=spec["destination"]["namespace"],
            source=spec["source"],
        )

    @property
    def release(self) -> str:
        return self.source["helm"]["releaseName"]

    @property
    def values(self) -> dict[str, Any]:
        return self.source["helm"].get("valuesObject") or {}


class Helm:
    def __init__(self) -> None:
        self._environment = os.environ | {
            "HELM_CACHE_HOME": str(CACHE / "helm" / "cache"),
            "HELM_CONFIG_HOME": str(CACHE / "helm" / "config"),
            "HELM_DATA_HOME": str(CACHE / "helm" / "data"),
        }
        self._built: set[Path] = set()

    def run(self, *arguments: str) -> str:
        completed = subprocess.run(
            ["helm", *arguments],
            check=False,
            env=self._environment,
            capture_output=True,
            text=True,
        )
        if completed.returncode != 0:
            raise SystemExit(
                f"helm {' '.join(arguments[:3])}: {completed.stderr.strip()}"
            )
        return completed.stdout

    def dependencies(self, chart: Path) -> None:
        if chart in self._built or not (chart / "Chart.yaml").read_text().count(
            "dependencies:"
        ):
            return
        self.run("dependency", "build", str(chart), "--skip-refresh")
        self._built.add(chart)


class Renderer:
    def __init__(self, helm: Helm, site: Path, registry: str | None) -> None:
        self._helm = helm
        self._site = site
        self._registry = registry

    def applications(self) -> list[Application]:
        return [
            Application.from_manifest(document)
            for document in yaml.safe_load_all(self._root(GITOPS))
            if document and document.get("kind") == "Application"
        ]

    def every_application(self) -> str:
        values = yaml.safe_load((GITOPS / "values.yaml").read_text())
        charts = {app.get("chart", name) for name, app in values["apps"].items()}
        with tempfile.TemporaryDirectory() as directory:
            chart = Path(directory) / "gitops"
            shutil.copytree(GITOPS, chart)
            pins = chart / "releases"
            pins.mkdir(exist_ok=True)
            for name in charts:
                (pins / f"{name}.yaml").write_text(
                    yaml.safe_dump({"version": STAND_IN_VERSION})
                )
            return self._root(chart)

    def _root(self, chart: Path) -> str:
        return self._helm.run(
            "template",
            "homelab",
            str(chart),
            "-f",
            str(GITOPS / "versions.yaml"),
            "-f",
            str(self._site),
            *(("--set", f"site.registry={self._registry}") if self._registry else ()),
        )

    def manifests(self, application: Application) -> str:
        with tempfile.NamedTemporaryFile("w", suffix=".yaml") as values:
            yaml.safe_dump(application.values, values)
            values.flush()
            rendered = self._helm.run(
                "template",
                application.release,
                *self._chart(application),
                "--namespace",
                application.namespace,
                "--include-crds",
                "--kube-version",
                KUBE_VERSION,
                *[
                    flag
                    for version in API_VERSIONS
                    for flag in ("--api-versions", version)
                ],
                "-f",
                values.name,
            )
        return portable(rendered)

    def _chart(self, application: Application) -> list[str]:
        source = application.source
        if "path" in source:
            chart = ROOT / source["path"]
            self._helm.dependencies(chart)
            return [str(chart)]
        version = str(source["targetRevision"])
        if source["repoURL"].startswith(("http://", "https://")):
            return [source["chart"], "--repo", source["repoURL"], "--version", version]
        return [f"oci://{source['repoURL']}/{source['chart']}", "--version", version]


def main() -> None:
    parser = argparse.ArgumentParser(prog="render")
    parser.add_argument("--site", type=Path, default=GITOPS / "site.example.yaml")
    parser.add_argument("--registry")
    parser.add_argument("--cluster", action="append", default=[])
    parser.add_argument("--only", action="append", default=[])
    parser.add_argument("--output", type=Path, default=CACHE / "render")
    arguments = parser.parse_args()

    renderer = Renderer(Helm(), arguments.site, arguments.registry)
    for application in renderer.applications():
        if arguments.cluster and application.cluster not in arguments.cluster:
            continue
        if arguments.only and application.name not in arguments.only:
            continue
        target = arguments.output / application.cluster / f"{application.name}.yaml"
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(renderer.manifests(application))
        print(target.relative_to(ROOT) if target.is_relative_to(ROOT) else target)
    if not arguments.cluster and not arguments.only:
        target = arguments.output / "root" / "applications.yaml"
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(renderer.every_application())
        print(target.relative_to(ROOT) if target.is_relative_to(ROOT) else target)


if __name__ == "__main__":
    main()
