# P4 — Test evidence

Isolated reference target only. The directory was new: discovery initially reported `Ran 0 tests` / `NO TESTS RAN` (exit 5). The first red used a runnable deny-only interface. Run from `docs/pairing`:

```sh
python3 -B -m unittest discover -v
python3 -B -m unittest -v test_pairing.Protocol.test_lookup_only
```

Substitute each test suffix below for `lookup_only`. The table extracts the preceding discovery count, observed assertion before implementation, successful focused rerun and subsequent discovery count from the execution logs. It records development-time assertions, not a way to reproduce red against the finished model. Proof fixtures evolved from symbolic labels to per-approval objects; the initial cross-invitation assertion used a shared label. The owner check uses the external registry. Additional post-green checks for cancellation and deferred ownership are characterization checks.

| Test suffix | Baseline | Red: AssertionError | Focused | Full green |
|---|---:|---|---|---:|
| `lookup_only` | 0 | `'denied' != 'pending'` | 1 OK | 1 OK |
| `lookup_requires_session` | 1 | `'pending' != 'denied'` | 1 OK | 2 OK |
| `authenticated_approval` | 2 | `'denied' != 'approved'` | 1 OK | 3 OK |
| `anonymous_approval` | 3 | `'approved' != 'denied'` | 1 OK | 4 OK |
| `wrong_fingerprint` | 4 | `'approved' != 'denied'` | 1 OK | 5 OK |
| `first_approval_wins` | 5 | `'approved' != 'denied'` | 1 OK | 6 OK |
| `physical_confirmation` | 6 | `'denied' != 'confirmed'` | 1 OK | 7 OK |
| `no_early_press` | 7 | `'confirmed' != 'denied'` | 1 OK | 8 OK |
| `button_required` | 8 | `'confirmed' != 'denied'` | 1 OK | 9 OK |
| `code_not_secret` | 9 | `'confirmed' != 'denied'` | 1 OK | 10 OK |
| `reject_unbound_proof` | 10 | `'confirmed' != 'denied'` | 1 OK | 11 OK |
| `single_use_proof` | 11 | `'confirmed' != 'denied'` | 1 OK | 12 OK |
| `enroll_before_deadline` | 12 | `'denied' != 'enrolled'` | 1 OK | 13 OK |
| `approval_alone_insufficient` | 13 | `'enrolled' != 'denied'` | 1 OK | 14 OK |
| `cannot_steal_confirmation` | 14 | `'enrolled' != 'denied'` | 1 OK | 15 OK |
| `expiry_inclusive` | 15 | `'enrolled' != 'denied'` | 1 OK | 16 OK |
| `atomic_owner` | 16 | `{} != {'key': 'A'}` | 1 OK | 17 OK |
| `enrollment_replay` | 17 | `'enrolled' != 'denied'` | 1 OK | 18 OK |
| `conflicting_owner` | 18 | `'enrolled' != 'denied'` | 1 OK | 19 OK |
| `consumed_invitation_cannot_confirm` | 19 | `'confirmed' != 'denied'` | 1 OK | 20 OK |
| `cancel_approved` | 20 | `'denied' != 'cancelled'` | 1 OK | 21 OK |
| `no_foreign_cancel` | 21 | `'cancelled' != 'denied'` | 1 OK | 22 OK |
| `device_cancel_pending` | 22 | `'denied' != 'cancelled'` | 1 OK | 23 OK |
| `cancel_is_terminal` | 23 | `'cancelled' != 'denied'` | 1 OK | 24 OK |
| `lookup_closed_after_approval` | 24 | `'pending' != 'denied'` | 1 OK | 25 OK |
| `no_reuse_after_unlink` | 25 | `'cancelled' != 'denied'` | 1 OK | 26 OK |
| `limit_failed_proofs` | 26 | `'confirmed' != 'throttled'` | 1 OK | 27 OK |
| `lookup_budget` | 27 | `'pending' != 'throttled'` | 1 OK | 28 OK |
| `conflict_ends_invitation` | 28 | `'enrolled' != 'denied'` | 1 OK | 29 OK |
| `expiry_is_terminal` | 29 | `'approved' != 'denied'` | 1 OK | 30 OK |
| `proof_bound_to_invitation` | 30 | `'confirmed' != 'denied'` | 1 OK | 31 OK |
| `proof_bound_to_approver` | 31 | `'denied' != 'confirmed'` | 1 OK | 32 OK |
| `reject_other_approval` | 32 | `'confirmed' != 'denied'` | 1 OK | 33 OK |
| `challenge_only_after_approval` | 33 | `<object object at …> is not None` | 1 OK | 34 OK |
| `unlink_cannot_revive_competing_invitation` | 34 | `'enrolled' != 'denied'` | 1 OK | 35 OK |
