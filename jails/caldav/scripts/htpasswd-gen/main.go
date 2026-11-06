// htpasswd-gen: reads a JSON array of {"name": "...", "password": "..."} objects on
// stdin, bcrypt-hashes each password, and writes an Apache-htpasswd-format file
// (name:$2y$...) to stdout - the exact format Radicale's htpasswd auth backend
// expects (htpasswd_encryption = bcrypt in files/config).
//
// Runs on the Ansible CONTROL node (delegate_to: localhost in the caldav role), not
// on the FreeBSD jail host - avoids needing py-passlib/py-bcrypt installed on mnemonic
// just for this one file. Go was chosen over a Python one-liner per repo convention
// (see authdns-zone-tool) - readable, no extra host dependency, same golang.org/x/crypto
// bcrypt implementation Radicale itself would use via passlib.
package main

import (
	"encoding/json"
	"fmt"
	"os"

	"golang.org/x/crypto/bcrypt"
)

type user struct {
	Name     string `json:"name"`
	Password string `json:"password"`
}

func main() {
	var users []user
	if err := json.NewDecoder(os.Stdin).Decode(&users); err != nil {
		fmt.Fprintln(os.Stderr, "htpasswd-gen: reading stdin JSON:", err)
		os.Exit(1)
	}

	for _, u := range users {
		if u.Name == "" || u.Password == "" {
			fmt.Fprintf(os.Stderr, "htpasswd-gen: user %q missing name or password\n", u.Name)
			os.Exit(1)
		}
		hash, err := bcrypt.GenerateFromPassword([]byte(u.Password), bcrypt.DefaultCost)
		if err != nil {
			fmt.Fprintf(os.Stderr, "htpasswd-gen: hashing password for %q: %v\n", u.Name, err)
			os.Exit(1)
		}
		fmt.Printf("%s:%s\n", u.Name, hash)
	}
}
