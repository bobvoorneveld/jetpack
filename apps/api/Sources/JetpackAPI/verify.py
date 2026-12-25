"""One isolated ceremony per process. Never log the input or exceptions."""
import base64
import json
import signal
import sys

signal.alarm(4)
from webauthn import verify_registration_response, verify_authentication_response
from webauthn.helpers import base64url_to_bytes
from webauthn.helpers.cose import COSEAlgorithmIdentifier


def verify(data):
    credential = data['credential']
    client = json.loads(base64url_to_bytes(credential['response']['clientDataJSON']))
    if client.get('crossOrigin', False) is not False or 'topOrigin' in client:
        raise ValueError()
    expected = dict(credential=credential, expected_origin=data['origin'], expected_rp_id=data['rp'],
                    expected_challenge=base64url_to_bytes(data['challenge']), require_user_verification=True)
    if 'publicKey' in data:
        if credential['response'].get('userHandle') != data['handle']:
            raise ValueError()
        result = verify_authentication_response(**expected, credential_public_key=base64.b64decode(data['publicKey']),
                                                credential_current_sign_count=data['count'])
        return dict(count=result.new_sign_count)
    result = verify_registration_response(**expected, supported_pub_key_algs=[COSEAlgorithmIdentifier.ECDSA_SHA_256])
    if result.credential_id != base64url_to_bytes(credential['id']) or len(result.credential_public_key) > 1024:
        raise ValueError()
    return dict(publicKey=base64.b64encode(result.credential_public_key).decode(), count=result.sign_count)


try:
    print(json.dumps(verify(json.load(sys.stdin))))
except Exception:
    sys.exit(2)
