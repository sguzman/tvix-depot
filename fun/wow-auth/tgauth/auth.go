package tgauth

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"log"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"time"
)

func checkAuthorization(botToken string, fields map[string]string) (string, error) {
	// Check if hash is provided
	hash, ok := fields["hash"]
	if !ok {
		return "", errors.New("hash parameter is missing")
	}

	// Create a copy of fields without the hash parameter
	dataFields := make(map[string]string)
	for k, v := range fields {
		if k != "hash" {
			dataFields[k] = v
		}
	}

	// Generate data_check_string by concatenating all fields in alphabetical order
	var keys []string
	for k := range dataFields {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	var dataCheckString strings.Builder
	for i, k := range keys {
		if i > 0 {
			dataCheckString.WriteString("\n")
		}
		dataCheckString.WriteString(fmt.Sprintf("%s=%s", k, dataFields[k]))
	}

	// Generate SHA256 hash of the bot token to use as secret key
	h := sha256.New()
	h.Write([]byte(botToken))
	secretKey := h.Sum(nil)

	// Generate HMAC-SHA256 signature
	mac := hmac.New(sha256.New, secretKey)
	mac.Write([]byte(dataCheckString.String()))
	expectedHash := hex.EncodeToString(mac.Sum(nil))

	// Verify the hash
	if expectedHash != hash {
		return "", errors.New("data verification failed: hash mismatch")
	}

	// Check if auth_date is present
	authDateStr, hasAuthDate := dataFields["auth_date"]
	if !hasAuthDate {
		return "", errors.New("auth_date parameter is missing")
	}

	// Verify that auth_date is not outdated (within last 10 minutes)
	authDateInt, err := strconv.ParseInt(authDateStr, 10, 64)
	if err != nil {
		return "", fmt.Errorf("invalid auth_date format: %w", err)
	}

	// Check if username is present
	username, hasUsername := dataFields["username"]
	if !hasUsername {
		return "", errors.New("username parameter is missing")
	}

	currentTime := time.Now().Unix()
	cutoff := currentTime - 60

	if authDateInt < cutoff {
		log.Println("SUSPICIOUS! outdated but valid authorization for user", username)
		return "", errors.New("authorization data is outdated")
	}

	return username, nil
}

func GetAuthenticatedUsername(token string, u *url.URL) (string, error) {
	fields := make(map[string]string)
	for k, v := range u.Query() {
		if len(v) == 0 {
			continue
		}

		fields[k] = v[0]
	}

	return checkAuthorization(token, fields)
}
