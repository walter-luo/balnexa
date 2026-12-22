# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""python -m bnx_exec run --kind KIND [--item ID ...]

Runs one job kind over the given items (no item = one item with item_id null: BACKUP, EVIDENCE_VERIFY). Exit codes:
0 every item staged, 2 configuration error, 3 at least one item not staged, 4 terminated (SIGTERM/SIGINT).
"""
import argparse
import sys

from . import docjobs, drive, gateway, neon, oplog, restore, runner, store


def tokens_for(cfg):
    if cfg.token_source == "github":                                  # WP11: scheduled GitHub Actions job (OIDC)
        return gateway.GithubOidcTokenProvider(cfg.exec_audience, env=cfg.env)
    if cfg.id_token_file:
        return gateway.StaticTokenProvider(path=cfg.id_token_file)
    return gateway.MetadataTokenProvider(cfg.exec_audience)


def build(cfg):
    gw = gateway.GatewayClient(cfg.gateway_url, tokens_for(cfg))
    completer = gateway.StagerCompleter(cfg.stager_dsn) if cfg.complete_via == "stager" else gw
    client = drive.DriveClient.from_env(cfg.env) if cfg.vault_kind == "drive" or cfg.doc_folders_spec else None
    if cfg.vault_kind == "drive":
        vault = drive.DriveStore(client, cfg.drive_vault_folder) if client else None
    else:
        vault = store.LocalStore(cfg.vault_root) if cfg.vault_root else None
    ctx = runner.Context(cfg,
                         artifacts=store.LocalStore(cfg.artifact_root) if cfg.artifact_root else None,
                         vault=vault,
                         evidence=store.LocalStore(cfg.evidence_root) if cfg.evidence_root else None,
                         provisioner=restore.LocalProvisioner(cfg.drill_conninfo, cfg.drill_admin, cfg.db_dir, cfg.drill_prefix)
                         if cfg.drill_conninfo else None)
    ctx.originals = ctx.documents = drive.DriveSource(client) if client else None
    ctx.logos = drive.DriveStore(client, cfg.logos_folder) if client and cfg.logos_folder else None     # WP12 LOGO_ARCHIVE
    ctx.oplog = (oplog.OplogDocs(client, cfg.oplog_folder, cfg.env.get("BNX_DOCS_API", oplog.DOCS_API))     # WP13 OPLOG_APPEND
                 if client and cfg.oplog_folder else None)
    second = drive.DriveClient.second_from_env(cfg.env) if cfg.second_vault else None                        # 9095 BACKUP_COPY
    ctx.vault2 = drive.DriveStore(second, cfg.drive2_vault_folder) if second else None
    ctx.neon = neon.NeonClient.from_env(cfg.env)
    return ctx, gw, completer


def main(argv=None):
    ap = argparse.ArgumentParser(prog="bnx_exec")
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--kind", required=True)
    r.add_argument("--item", action="append", default=[])
    a = ap.parse_args(argv)
    cfg = runner.Config()
    missing = cfg.missing(a.kind)
    if missing:
        runner.Context(cfg).log("config_error", reason="MISSING", fields=sorted(missing))
        return runner.EXIT_CONFIG
    ctx, gw, completer = build(cfg)
    runner.install_signals(ctx)
    items = a.item
    if not items and a.kind == "DOC_DISCOVER":
        items = docjobs.plan_discover(ctx)
    elif not items and a.kind in ("DOC_PROCESS", "INDEX_CONSUME"):
        items = gw.due(a.kind)
    if not items and a.kind in ("DOC_DISCOVER", "DOC_PROCESS", "INDEX_CONSUME"):
        ctx.log("nothing_due", kind=a.kind)
        return runner.EXIT_OK
    code, _ = runner.run_items(ctx, gw, completer, a.kind, items or [None])
    return code


if __name__ == "__main__":
    sys.exit(main())
