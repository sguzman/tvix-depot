package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"flag"
	"fmt"
	"log"
	"net/http"
	"sync"

	"tvl.fyi/fun/wow-auth/tgauth"
	"tvl.fyi/fun/wow-auth/vmangos"
)

var (
	defaultDir string

	dir      = flag.String("dir", defaultDir, "directory to serve files from")
	port     = flag.String("port", "5240", "port to listen on")
	botToken = flag.String("bot-token", "", "telegram bot token")

	mangosLogin    = flag.String("mangos-login", "", "mangos admin username")
	mangosPassword = flag.String("mangos-password", "", "mangos admin password")
	mangosHost     = flag.String("mangos-host", "127.0.0.1", "mangos hostname")
	mangosPort     = flag.Int("mangos-port", 5239, "mangos SOAP port")

	mangosClient vmangos.SoapClient
	mangosLock   sync.Mutex
)

func generateInitialPassword(username, secretToken string) string {
	h := hmac.New(sha256.New, []byte(secretToken))
	h.Write([]byte(username))
	digest := h.Sum(nil)
	encoded := base64.StdEncoding.EncodeToString(digest)

	var result []byte
	for i := 0; i < len(encoded) && len(result) < 10; i++ {
		c := encoded[i]
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') {
			result = append(result, c)
		} else if c >= 'A' && c <= 'Z' {
			result = append(result, c+32)
		}
	}

	return string(result[:8])
}

func tgauthHandler(w http.ResponseWriter, r *http.Request) {
	username, err := tgauth.GetAuthenticatedUsername(*botToken, r.URL)
	if err != nil {
		log.Println("Telegram authentication failure", err)
		w.WriteHeader(http.StatusUnauthorized)
		fmt.Fprintln(w, "invalid credentials, sorry")
		return
	}

	mangosLock.Lock()
	defer mangosLock.Unlock()

	exists, err := mangosClient.AccountExists(username)
	if err != nil {
		log.Println("mangos account check error", err)
		w.WriteHeader(http.StatusInternalServerError)
		fmt.Fprintln(w, "something went wrong, sorry")
		return
	}

	password := generateInitialPassword(username, *botToken)

	if exists {
		log.Println("create request for already existing account", username)
		w.WriteHeader(http.StatusOK)
		fmt.Fprintf(w, "you already have an account, your initial password was probably %s unless you changed it", password)
		return
	}

	err = mangosClient.CreateAccount(username, password)
	if err != nil {
		log.Println("mangos account creation error", err)
		w.WriteHeader(http.StatusInternalServerError)
		fmt.Fprintln(w, "something went wrong, sorry")
		return
	}

	fmt.Fprintln(w, "created your account!\n\nusername: %s\n password: %s\n(you can change these ingame using the `.account` command)\n\nget the client here (win/linux): http://nevsky.tvl.fyi/blobs/wow1121.zip")
}

func main() {
	flag.Parse()

	if *botToken == "" {
		log.Fatalf("bot token is required")
	}

	if *mangosLogin == "" || *mangosPassword == "" {
		log.Fatalf("mangos credentials are required")
	}

	mangosClient = vmangos.NewSoapClient(*mangosLogin, *mangosPassword, *mangosHost, *mangosPort)

	mux := http.NewServeMux()
	fileServer := http.FileServer(http.Dir(*dir))
	mux.Handle("/", fileServer)

	// Register custom routes here
	// Example: mux.HandleFunc("/api", apiHandler)

	mux.HandleFunc("/tgauth", tgauthHandler)

	log.Println("starting server")

	http.ListenAndServe(":"+*port, mux)
}
