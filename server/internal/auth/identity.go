// Package auth holds the secrets that keep the hub private: its TLS
// certificate, the local token for clients on this Mac, the list of paired
// tablets, the pairing code and proofs, and the limit on failed connections.
package auth

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"os"
	"path/filepath"
	"time"

	"kobodraw/internal/store"
)

const (
	certFile = "hub-cert.pem"
	keyFile  = "hub-key.pem"
	// certYears is how long a new certificate stays valid. Tablets pin the
	// certificate itself, so its dates matter only to tools that read them.
	certYears = 50
)

// Identity is the hub's TLS certificate and the fingerprint tablets pin.
type Identity struct {
	Cert tls.Certificate
	// Fingerprint is the SHA-256 of the certificate in DER form as 64
	// lowercase hex characters.
	Fingerprint string
}

// Fingerprint returns the SHA-256 of a DER certificate as lowercase hex.
func Fingerprint(der []byte) string {
	sum := sha256.Sum256(der)
	return hex.EncodeToString(sum[:])
}

// LoadIdentity reads the certificate and key from dir, making a new
// self-signed ECDSA P-256 pair on first use. When only one of the two files
// exists it fails rather than replace the certificate tablets have pinned.
func LoadIdentity(dir string) (Identity, error) {
	certPath, keyPath := filepath.Join(dir, certFile), filepath.Join(dir, keyFile)
	haveCert, haveKey := exists(certPath), exists(keyPath)
	if haveCert != haveKey {
		return Identity{}, fmt.Errorf("only one of %s and %s exists; delete both to make a new certificate, then pair every tablet again", certPath, keyPath)
	}
	if !haveCert {
		if err := createIdentity(certPath, keyPath); err != nil {
			return Identity{}, err
		}
	}
	cert, err := tls.LoadX509KeyPair(certPath, keyPath)
	if err != nil {
		return Identity{}, fmt.Errorf("load hub certificate: %w", err)
	}
	return Identity{Cert: cert, Fingerprint: Fingerprint(cert.Certificate[0])}, nil
}

func exists(path string) bool {
	_, err := os.Stat(path)
	return !errors.Is(err, os.ErrNotExist)
}

func createIdentity(certPath, keyPath string) error {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return fmt.Errorf("make hub key: %w", err)
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 127))
	if err != nil {
		return fmt.Errorf("make certificate serial: %w", err)
	}
	now := time.Now()
	tmpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: "kobo-draw hub"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(certYears, 0, 0),
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		return fmt.Errorf("make hub certificate: %w", err)
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return fmt.Errorf("encode hub key: %w", err)
	}
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER})
	if err := store.WriteFileMode(keyPath, keyPEM, store.PrivateFile); err != nil {
		return fmt.Errorf("write hub key: %w", err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	if err := store.WriteFileMode(certPath, certPEM, store.PrivateFile); err != nil {
		return fmt.Errorf("write hub certificate: %w", err)
	}
	return nil
}
