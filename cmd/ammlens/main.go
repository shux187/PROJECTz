// Command ammlens will be the project's command. Nothing is built yet, so it says so and fails.
package main

import (
	"fmt"
	"os"
)

func main() {
	_, _ = fmt.Fprintln(os.Stderr, "ammlens: not built yet")
	os.Exit(2)
}
