package ai.d1v.android.demo

/** The Terminal tab's project list, shaped like the backend's. Shells are never started in the demo. */
internal fun Demo.terminalDemo() {
    on("GET", "/api/projects") {
        """{"projects":[
            {"id":"demo-1","project_name":"Bloom Florist","project_description":"Online shop for a neighborhood florist with same-day delivery slots.","status":"active"},
            {"id":"demo-2","project_name":"Trailhead","project_description":"Hiking route planner with offline maps and elevation profiles.","status":"active"},
            {"id":"demo-3","project_name":"Ledgerly","project_description":"Invoicing dashboard for freelancers, with Stripe payouts.","status":"active"},
            {"id":"demo-4","project_name":"Old Draft","project_description":"","status":"archived"}
        ]}"""
    }
}
