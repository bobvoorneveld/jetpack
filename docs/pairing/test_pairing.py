import unittest

from pairing import Invitation


class Protocol(unittest.TestCase):
    def setUp(self):
        self.owners = {}
        self.invite = Invitation(self.owners)
        self.send = self.invite.step

    def confirm(self):
        return self.send('confirm', secret='device', physical=True,
                         proof=(self.invite.challenge, 'A'))

    def test_lookup_only(self):
        result = self.send('lookup', user='A')
        self.assertEqual(result, 'pending')

    def test_lookup_requires_session(self):
        self.assertEqual(self.send('lookup'), 'denied')

    def test_authenticated_approval(self):
        self.assertEqual(self.send('approve', user='A', fingerprint='key'), 'approved')

    def test_anonymous_approval(self):
        self.assertEqual(self.send('approve', fingerprint='key'), 'denied')

    def test_wrong_fingerprint(self):
        self.assertEqual(self.send('approve', user='A', fingerprint='other'), 'denied')

    def test_first_approval_wins(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.send('approve', user='B', fingerprint='key'), 'denied')

    def test_physical_confirmation(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.confirm(), 'confirmed')

    def test_no_early_press(self):
        self.assertEqual(self.confirm(), 'denied')

    def test_button_required(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.send('confirm', secret='device', physical=False, proof=(self.invite.challenge, 'A')), 'denied')

    def test_code_not_secret(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.send('confirm', secret='code', physical=True, proof=(self.invite.challenge, 'A')), 'denied')

    def test_reject_unbound_proof(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.send('confirm', secret='device', physical=True, proof='other-session'), 'denied')

    def test_single_use_proof(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.assertEqual(self.confirm(), 'denied')

    def test_enroll_before_deadline(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.assertEqual(self.send('pair', user='A', now=299), 'enrolled')

    def test_approval_alone_insufficient(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.send('pair', user='A'), 'denied')

    def test_cannot_steal_confirmation(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.assertEqual(self.send('pair', user='B'), 'denied')

    def test_expiry_inclusive(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.assertEqual(self.send('pair', user='A', now=300), 'denied')

    def test_atomic_owner(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.send('pair', user='A')
        self.assertEqual(self.owners, {'key': 'A'})

    def test_enrollment_replay(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.send('pair', user='A')
        self.assertEqual(self.send('pair', user='A'), 'denied')

    def test_conflicting_owner(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.owners['key'] = 'B'
        self.assertEqual(self.send('pair', user='A'), 'denied')

    def test_consumed_invitation_cannot_confirm(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.send('pair', user='A')
        self.assertEqual(self.confirm(), 'denied')

    def test_cancel_approved(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.send('cancel', user='A'), 'cancelled')

    def test_no_foreign_cancel(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.send('cancel', user='B'), 'denied')

    def test_device_cancel_pending(self):
        self.assertEqual(self.send('cancel', secret='device'), 'cancelled')

    def test_cancel_is_terminal(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.send('cancel', user='A')
        self.assertEqual(self.send('pair', user='A'), 'denied')
        self.assertEqual(self.send('cancel', user='A'), 'denied')

    def test_lookup_closed_after_approval(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.send('lookup', user='B'), 'denied')

    def test_no_reuse_after_unlink(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.send('pair', user='A')
        self.owners.clear()
        self.assertEqual(self.send('cancel', user='A'), 'denied')

    def test_unlink_cannot_revive_competing_invitation(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.confirm(), 'confirmed')
        winner = Invitation(self.owners)
        winner.step('approve', user='B', fingerprint='key')
        winner.step('confirm', secret='device', physical=True, proof=(winner.challenge, 'B'))
        self.assertEqual(winner.step('pair', user='B'), 'enrolled')
        self.owners.clear()  # Unlink before the competitor receives another event.
        self.assertEqual(self.send('pair', user='A'), 'denied')
        self.assertEqual(self.invite.state, 'conflict')
        self.assertEqual(self.owners, {})

    def test_limit_failed_proofs(self):
        self.send('approve', user='A', fingerprint='key')
        for _ in range(5):
            self.assertEqual(self.send('confirm', secret='device', physical=True, proof='wrong'), 'denied')
        self.assertEqual(self.confirm(), 'throttled')

    def test_lookup_budget(self):
        for _ in range(5):
            self.assertEqual(self.send('lookup', user='A'), 'pending')
        self.assertEqual(self.send('lookup', user='A', now=59), 'throttled')
        self.assertEqual(self.send('lookup', user='B', now=59), 'pending')
        self.assertEqual(self.send('lookup', user='A', now=60), 'pending')

    def test_conflict_ends_invitation(self):
        self.send('approve', user='A', fingerprint='key')
        self.confirm()
        self.owners['key'] = 'B'
        self.assertEqual(self.send('pair', user='A'), 'denied')
        self.owners.clear()
        self.assertEqual(self.send('pair', user='A'), 'denied')

    def test_expiry_is_terminal(self):
        self.assertEqual(self.send('lookup', user='A', now=300), 'denied')
        self.assertEqual(self.send('approve', user='A', fingerprint='key'), 'denied')

    def test_proof_bound_to_invitation(self):
        self.send('approve', user='A', fingerprint='key')
        other = Invitation(self.owners)
        other.step('approve', user='A', fingerprint='key')
        proof = (self.invite.challenge, 'A')
        self.assertEqual(other.step('confirm', secret='device', physical=True, proof=proof), 'denied')

    def test_proof_bound_to_approver(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.confirm(), 'confirmed')
        self.assertEqual(self.owners, {})

    def test_reject_other_approval(self):
        self.send('approve', user='A', fingerprint='key')
        self.assertEqual(self.send('confirm', secret='device', physical=True, proof=(self.invite.challenge, 'B')), 'denied')

    def test_challenge_only_after_approval(self):
        self.assertIsNone(self.invite.challenge)