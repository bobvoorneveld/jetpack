"""Synthetic inputs only. No transport, credentials or cryptography."""


from weakref import WeakSet


class Invitation:
    _live = WeakSet()

    def __init__(self, owners):
        self.owners = owners
        self.challenge = None
        self.user = None
        self.failures = 0
        self.lookups = {}
        self.state = 'pending'
        self._live.add(self)

    def step(self, event, *, user=None, now=0, secret=None, fingerprint=None,
             physical=False, proof=None):
        if self.state in ('cancelled', 'enrolled', 'expired', 'conflict'):
            return 'denied'
        if 'key' in self.owners:
            self.state = 'conflict'
            return 'denied'
        if now >= 300:
            self.state = 'expired'
            return 'denied'
        if event == 'cancel' and (secret == 'device' or (user and user == self.user)):
            self.state = 'cancelled'
            return 'cancelled'
        if event == 'lookup' and user and self.state == 'pending':
            recent = [t for t in self.lookups.get(user, []) if t > now - 60]
            if len(recent) >= 5:
                return 'throttled'
            self.lookups[user] = recent + [now]
            return 'pending'
        if event == 'approve' and user and fingerprint == 'key' and self.state == 'pending':
            self.state = 'approved'
            self.user = user
            self.challenge = object()
            return 'approved'
        if event == 'confirm' and self.state == 'approved':
            if self.failures >= 5:
                return 'throttled'
            if not physical or secret != 'device' or proof != (self.challenge, self.user):
                self.failures += 1
                return 'denied'
            self.state = 'confirmed'
            return 'confirmed'
        if event == 'pair' and self.state == 'confirmed' and user == self.user:
            self.state = 'enrolled'
            self.owners['key'] = user
            # Each owner map models one independent world with a single fingerprint.
            for other in self._live:
                if other.owners is self.owners and other.state in ('pending', 'approved', 'confirmed'):
                    other.state = 'conflict'
            return 'enrolled'
        return 'denied'