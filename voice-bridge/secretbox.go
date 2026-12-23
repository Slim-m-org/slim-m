// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"golang.org/x/crypto/nacl/secretbox"
)

// secretBox is XSalsa20 with Poly1305 as a cipher.AEAD. It knows no additional data: what is given
// as such is not protected.
type secretBox [32]byte

func (secretBox) NonceSize() int { return 24 }

func (secretBox) Overhead() int { return secretbox.Overhead }

func (key secretBox) Seal(dst, nonce, plain, _ []byte) []byte {
	return secretbox.Seal(dst, plain, (*[24]byte)(nonce), (*[32]byte)(&key))
}

func (key secretBox) Open(_, nonce, sealed, _ []byte) ([]byte, error) {
	// The box does not open in place, so dst is not used.
	plain, ok := secretbox.Open(nil, sealed, (*[24]byte)(nonce), (*[32]byte)(&key))
	if !ok {
		return nil, errPacket
	}
	return plain, nil
}
