package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"flag"
	"fmt"
	"html/template"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"syscall"

	"tvl.fyi/fun/wow-auth/tgauth"
	"tvl.fyi/fun/wow-auth/vmangos"
)

var (
	defaultDir string

	dir      = flag.String("dir", defaultDir, "template directory")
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

func sendError(w http.ResponseWriter, status int, message string) {
	w.WriteHeader(status)
	err := renderTemplate(w, "error", map[string]string{
		"error": message,
	})
	if err != nil {
		log.Println("failed to render error:", err)
	}
}

var known = make(map[string]struct{})

func accountExists(username string) (bool, error) {
	if _, exists := known[username]; exists {
		return true, nil
	}

	exists, err := mangosClient.AccountExists(username)
	if exists {
		known[username] = struct{}{}
	}

	return exists, err
}

func tgauthHandler(w http.ResponseWriter, r *http.Request) {
	username, err := tgauth.GetAuthenticatedUsername(*botToken, r.URL)
	if err != nil {
		log.Println("Telegram authentication failure", err)
		sendError(w, http.StatusUnauthorized, "Telegram authentication failed, sorry. Or are you trying to trick us?")
		return
	}

	mangosLock.Lock()
	defer mangosLock.Unlock()

	exists, err := accountExists(username)
	if err != nil {
		log.Println("mangos account check error", err)
		sendError(w, http.StatusInternalServerError, "something went wrong, sorry")
		return
	}

	password := generateInitialPassword(username, *botToken)

	if exists {
		log.Println("create request for already existing account", username)
		err := renderTemplate(w, "success", map[string]string{
			"message":  "You already have an account! Your password is (probably) displayed below, unless you changed it.",
			"username": username,
			"password": password,
		})
		if err != nil {
			log.Println("failed to send response:", err)
		}
		return
	}

	err = mangosClient.CreateAccount(username, password)
	if err != nil {
		log.Println("mangos account creation error", err)
		w.WriteHeader(http.StatusInternalServerError)
		fmt.Fprintln(w, "something went wrong, sorry")
		return
	}

	known[username] = struct{}{}

	err = renderTemplate(w, "success", map[string]string{
		"message":  "Account successfully created, welcome!",
		"username": username,
		"password": password,
	})
	if err != nil {
		log.Println("failed to send response:", err)
	}
}

var (
	templateCache = make(map[string]*template.Template)
	templateLock  sync.RWMutex
)

func renderTemplate(w io.Writer, name string, values any) error {
	templateLock.RLock()
	tmpl, exists := templateCache[name]
	templateLock.RUnlock()

	if !exists {
		var err error
		tmpl, err = template.ParseFiles(filepath.Join(*dir, name+".html"))
		if err != nil {
			return fmt.Errorf("failed to load template: %w", err)
		}

		templateLock.Lock()
		templateCache[name] = tmpl
		templateLock.Unlock()
	}

	err := tmpl.Execute(w, values)
	if err != nil {
		return fmt.Errorf("failed to run template %q: %w", name, err)
	}

	return nil
}

func handleFlushSignal() {
	c := make(chan os.Signal, 1)
	signal.Notify(c, syscall.SIGHUP)

	log.Println("registering template reloading handler")

	go func() {
		for range c {
			templateLock.Lock()
			templateCache = make(map[string]*template.Template)
			templateLock.Unlock()
		}
	}()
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
	handleFlushSignal()

	mux := http.NewServeMux()
	fileServer := http.FileServer(http.Dir(*dir))
	mux.Handle("/", fileServer)

	mux.HandleFunc("/tgauth", tgauthHandler)

	log.Println("starting server")

	http.ListenAndServe(":"+*port, mux)
}
