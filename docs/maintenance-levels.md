# Maintenance levels for the final RC

This procedure is prepared for the final RC. It does not change the published
RC set or its image pins. Use it only after the compatible Data Plane, Control
Plane, Rollouts plugin and Console have shipped together.

The upgrade into maintenance levels still requires finishing or cancelling
open Rollouts before enabling the existing maintenance mode. The old runtime
cannot drain a Rollout while that mode is enabled.

## Subsequent upgrades

1. Back up the orchestrator and plugin databases, values, installed packages,
   grants and trust records. Verify their independent restore procedure.
2. Open **Administration > Maintenance** and select **Drain accepted work**. New ordinary
   Deployments and queue entries are refused. Already admitted Rollouts can
   progress, receive approvals, resume, cancel and roll back. New Rollout roots,
   Drift runs and customer CI submissions remain blocked.
3. Settle open Rollouts and wait for **Ready for maintenance** for the selected drain revision.
   Drain readiness requires no active or suspended Core operation grant and no
   parked plugin work, including paused and rolling-back Rollouts. A missing or
   incompatible plugin report cannot establish readiness. If an old Rollouts
   plugin cannot report its level, the Console offers only the existing pause.
4. Upgrade the compatible component set and plugin packages. Follow the exact
   chart version's install instructions. Recheck readiness after package changes.
5. Check Pod readiness and the Console. Use a dry run for the Deployment smoke
   check while maintenance is enabled. A plan-only Deployment creates new work
   and is refused in both maintenance levels.
6. Select **Resume deployments** to accept new work. Wait for the matching revision to converge
   across the services and plugins.

**Pause** stops plugin progression. Its Ready state means accepted effects have
settled and plugins are paused; it does not mean every Rollout is finished.
Switching from drain to pause mid-wave leaves those Rollouts open.

An ambiguous pending Rollouts command is retained for safe recovery. If a
prepare or start cannot settle during drain, return to off, let that command
reconcile, then finish or cancel the Rollout before draining again. Never remove
the pending journal to make readiness turn green.

## Compatibility and recovery

Roll out the new Data Plane and Control Plane, then the Rollouts plugin and
Console. The policy keeps `enabled: true` for both drain and pause, so older
components pause. A legacy `enabled: true` write selects pause. A policy write
accepts either `maintenance` or legacy `enabled`, never both, and retains the
normal permission and revision checks.

Maintenance does not stop the services, perform an upgrade, create a backup or
prove that old binaries can write newer schemas. After a migration, use the
component's tested full restore or compatible forward recovery. Image replacement
and Helm rollback alone are not database recovery.
