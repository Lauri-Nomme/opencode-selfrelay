import { create } from "@opentunnel/client"

const api = process.env.OPENTUNNEL_API ?? "https://relay.example.com"
const route = process.env.TUNNEL_ROUTE ?? "0123456789abcdef"
const target = process.env.TUNNEL_TARGET ?? "127.0.0.1:49374"

const client = create({ api })
const connection = await client.tunnel.connect({ routes: { [route]: target } })

console.log(`tunnel ${route} -> ${target} at ${connection.urls[route]}`)

// The SDK reconnects by itself; this only resolves when the tunnel stops for good.
await connection.closed
throw new Error("tunnel closed")
