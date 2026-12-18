import Foundation

// `Dew Passwords`: Apple Passwords' keeper (`ApplePasswordsKeeperProcess`), a plain process that holds the helper's pipes
// and the pairing past Dew's quit. Dew starts it; started any other way, it does nothing.
ApplePasswordsKeeperProcess.runIfKeeper()
exit(64)
