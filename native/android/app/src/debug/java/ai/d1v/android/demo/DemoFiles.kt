package ai.d1v.android.demo

import org.json.JSONArray
import org.json.JSONObject

private val contents = mapOf(
    "lib/slots.ts" to
        "import { formatInTimeZone } from \"date-fns-tz\"\n\n// Same-day delivery closes at 2 pm in the shop's time zone.\nexport const CUTOFF_HOUR = 14\n\nexport type Slot = {\n  id: string\n  label: string\n  capacity: number\n  booked: number\n}\n\nexport function isSameDayOpen(now: Date, zone: string): boolean {\n  const hour = Number(formatInTimeZone(now, zone, \"H\"))\n  return hour < CUTOFF_HOUR\n}\n\nexport function isFull(slot: Slot): boolean {\n  return slot.booked >= slot.capacity\n}\n\nexport function slotsFor(date: Date): Slot[] {\n  return [\n    { id: \"am\", label: \"9 – 12\", capacity: 8, booked: 3 },\n    { id: \"noon\", label: \"12 – 15\", capacity: 8, booked: 8 },\n    { id: \"pm\", label: \"15 – 18\", capacity: 6, booked: 1 },\n  ]\n}\n",
    "lib/slots.test.ts" to
        "import { describe, expect, it } from \"vitest\"\nimport { isFull, isSameDayOpen } from \"./slots\"\n\ndescribe(\"slots\", () => {\n  it(\"closes same-day delivery at 2 pm\", () => {\n    expect(isSameDayOpen(new Date(\"2026-12-09T14:00:00+08:00\"), \"Asia/Singapore\")).toBe(false)\n  })\n\n  it(\"marks a slot full\", () => {\n    expect(isFull({ id: \"a\", label: \"\", capacity: 2, booked: 2 })).toBe(true)\n  })\n})\n",
    "lib/orders.ts" to
        "export type Order = {\n  id: string\n  deliveryDate: string\n  slotId: string\n  total: number\n}\n\nexport async function createOrder(input: Omit<Order, \"id\">): Promise<Order> {\n  // TODO: charge the card before saving\n  return { id: crypto.randomUUID(), ...input }\n}\n",
    "app/api/slots/route.ts" to
        "import { NextResponse } from \"next/server\"\nimport { isSameDayOpen, slotsFor } from \"@/lib/slots\"\n\nexport async function GET(request: Request) {\n  const date = new Date(new URL(request.url).searchParams.get(\"date\") ?? Date.now())\n  const open = isSameDayOpen(new Date(), \"Asia/Singapore\")\n  return NextResponse.json({ open, slots: slotsFor(date) })\n}\n",
    "app/checkout/SlotPicker.tsx" to
        "\"use client\"\n\nimport type { Slot } from \"@/lib/slots\"\n\nexport function SlotPicker({ slots, value, onChange }: { slots: Slot[]; value?: string; onChange: (id: string) => void }) {\n  return (\n    <fieldset className=\"slots\">\n      {slots.map((slot) => (\n        <label key={slot.id} aria-disabled={slot.booked >= slot.capacity}>\n          <input type=\"radio\" checked={value === slot.id} disabled={slot.booked >= slot.capacity} onChange={() => onChange(slot.id)} />\n          {slot.label}\n        </label>\n      ))}\n    </fieldset>\n  )\n}\n",
    "app/checkout/CheckoutForm.tsx" to
        "\"use client\"\n\nimport { useState } from \"react\"\nimport { SlotPicker } from \"./SlotPicker\"\n\nexport function CheckoutForm({ cart, slots }) {\n  const [slot, setSlot] = useState<string>()\n  return (\n    <form>\n      <SlotPicker slots={slots} value={slot} onChange={setSlot} />\n      <button disabled={!slot}>Place order</button>\n    </form>\n  )\n}\n",
    "app/checkout/page.tsx" to
        "export default async function CheckoutPage() {\n  const cart = await getCart()\n  return <CheckoutForm cart={cart} />\n}\n",
    "app/components/Banner.tsx" to
        "export function Banner({ message }: { message: string }) {\n  return <div className=\"banner\">{message}</div>\n}\n",
    "app/globals.css" to
        ":root {\n  --accent: #d6336c;\n}\n\n/* Storefront banner */\n.banner {\n  padding: 12px 16px;\n  background: var(--accent);\n  color: white;\n}\n",
    "app/layout.tsx" to
        "export default function RootLayout({ children }: { children: React.ReactNode }) {\n  return (\n    <html lang=\"en\">\n      <body>{children}</body>\n    </html>\n  )\n}\n",
    "app/page.tsx" to
        "import { Banner } from \"./components/Banner\"\n\nexport default function Home() {\n  return (\n    <main>\n      <Banner message=\"Free same-day delivery before 2 pm\" />\n      <h1>Bloom Florist</h1>\n    </main>\n  )\n}\n",
    "README.md" to
        "# Bloom Florist\n\nOnline shop for a neighborhood florist.\n\n## Develop\n\n```sh\nnpm install\nnpm run dev\n```\n",
    "package.json" to
        "{\n  \"name\": \"bloom\",\n  \"version\": \"0.4.0\",\n  \"private\": true,\n  \"scripts\": {\n    \"dev\": \"next dev\",\n    \"build\": \"next build\",\n    \"test\": \"vitest run\"\n  },\n  \"dependencies\": {\n    \"next\": \"15.1.0\",\n    \"react\": \"19.0.0\"\n  }\n}\n",
    "schema.sql" to
        "-- Delivery slots\nCREATE TABLE slots (\n  id TEXT PRIMARY KEY,\n  label TEXT NOT NULL,\n  capacity INTEGER NOT NULL DEFAULT 8\n);\n\nSELECT id, label FROM slots WHERE capacity > 0 ORDER BY label;\n",
    "public/logo.png" to
        "iVBORw0KGgoAAAANSUhEUgAAADAAAAAwCAIAAADYYG7QAAAAiklEQVR42u3Yuw2AMBCDYe/EWpmXOahooecRTlHi+JClG+Arzz+ObZc6GGTQHNC6lMgxQEFKMwtDKQ0scDRxEziUOAtkzacJfE3dlAc0VFMxYZbmzZQBRNM8muRBZM3dZJBBBhlkkEF/A/n9KH5hu4DkVoeHYtJtr1g/FPuQaEFTbIyiFdbh3KDLnQ4OEG7YumKdAAAAAElFTkSuQmCC",
)

/** The same project tree as the Apple demo, for every project. */
private fun tree(): String {
    fun folder(name: String, prefix: String): JSONObject {
        val inside = contents.keys.filter { it.startsWith(prefix) }.map { it.removePrefix(prefix) }
        val children = JSONArray()
        inside.map { it.substringBefore('/') }.distinct().forEach { child ->
            if (child in inside) children.put(JSONObject().put("name", child).put("is_directory", false))
            else children.put(folder(child, "$prefix$child/"))
        }
        return JSONObject().put("name", name).put("is_directory", true).put("children", children)
    }
    return folder("bloom-florist", "").toString()
}

internal fun Demo.filesDemo() {
    on("GET", "/api/projects/storage/{id}/structure") { tree() }
    for (depth in 1..5) {
        on("GET", "/api/projects/storage/{id}/files/" + (1..depth).joinToString("/") { "{p$it}" }) { call ->
            val path = call.params.drop(1).joinToString("/")
            val text = contents[path].orEmpty()
            JSONObject().put("path", path).put("content", text).put("is_binary", path.endsWith(".png"))
                .put("size", text.toByteArray().size).toString()
        }
    }
    on("POST", "/api/projects/storage/{id}/upload") { """{"path":"saved"}""" }
}
