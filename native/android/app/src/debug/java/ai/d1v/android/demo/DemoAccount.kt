package ai.d1v.android.demo

internal fun Demo.accountDemo() {
    on("GET", "/api/user/info") { """{"id":1,"nickname":"Alex Chen","slug":"alex","email":"alex@example.com","picture":""}""" }
    on("GET", "/api/organizations/context/current") { """{"organizations":[{"id":7,"name":"Studio team","slug":"studio"}]}""" }
}
