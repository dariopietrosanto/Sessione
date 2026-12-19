import Foundation

// Lo stesso eseguibile fa due cose:
//   Sessione          → l'app (finestra, barra dei menu, widget)
//   Sessione --mcp    → server MCP su stdin/stdout per Claude (nessuna finestra)
if CommandLine.arguments.contains("--mcp") {
    MCPServer().run()
    exit(0)
}
MainActor.assumeIsolated {
    SessioneApp.main()
}
