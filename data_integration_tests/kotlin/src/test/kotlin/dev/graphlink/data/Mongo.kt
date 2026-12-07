package dev.graphlink.data

import com.mongodb.kotlin.client.coroutine.MongoClient
import com.mongodb.kotlin.client.coroutine.MongoDatabase
import kotlinx.coroutines.runBlocking
import org.bson.Document
import java.io.File

/** One client for every suite; each suite uses its own database. */
object Mongo {
    private val client: MongoClient by lazy { MongoClient.create(System.getenv("MONGO_URI") ?: "mongodb://127.0.0.1:27917") }

    fun database(name: String): MongoDatabase = client.getDatabase(name)

    /** The documents the command contract seeds, by collection. */
    fun seed(): Document = Document.parse(File("../cases/binder_cases.json").readText()).get("seed", Document::class.java)
}

/** Runs a test body in a coroutine; JUnit needs the test method to return Unit. */
fun io(block: suspend () -> Unit): Unit = runBlocking { block() }
