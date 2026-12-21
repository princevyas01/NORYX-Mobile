package org.json

class JSONException(message: String? = null) : RuntimeException(message)

/** Small JSON-object facade for deterministic JVM tests; not shipped in the Android app. */
class JSONObject {
    private val values = linkedMapOf<String, Any?>()

    constructor()
    constructor(value: String) {
        val parser = ObjectParser(value)
        values.putAll(parser.parse())
    }

    fun keys(): MutableIterator<String> = values.keys.iterator()
    fun optJSONObject(name: String): JSONObject? = values[name] as? JSONObject
    fun optString(name: String, fallback: String): String = values[name] as? String ?: fallback
    fun optLong(name: String, fallback: Long): Long = (values[name] as? Number)?.toLong() ?: fallback
    fun put(name: String, value: Any?): JSONObject { values[name] = value; return this }

    override fun toString(): String = values.entries.joinToString(prefix = "{", postfix = "}") { (key, value) ->
        "${quote(key)}:${render(value)}"
    }

    private fun render(value: Any?): String = when (value) {
        null -> "null"
        is String -> quote(value)
        is Number, is Boolean -> value.toString()
        is JSONObject -> value.toString()
        else -> quote(value.toString())
    }

    private fun quote(value: String): String = buildString {
        append('"')
        value.forEach { char ->
            when (char) {
                '\\' -> append("\\\\")
                '"' -> append("\\\"")
                '\n' -> append("\\n")
                '\r' -> append("\\r")
                '\t' -> append("\\t")
                else -> if (char.code < 0x20) append("\\u%04x".format(char.code)) else append(char)
            }
        }
        append('"')
    }

    private class ObjectParser(private val source: String) {
        private var index = 0

        fun parse(): Map<String, Any?> {
            val result = parseObject()
            skipWhitespace()
            if (index != source.length) fail("Trailing JSON data")
            return result
        }

        private fun parseObject(): Map<String, Any?> {
            expect('{')
            skipWhitespace()
            val result = linkedMapOf<String, Any?>()
            if (peek('}')) { index++; return result }
            while (true) {
                skipWhitespace()
                val key = parseString()
                skipWhitespace()
                expect(':')
                skipWhitespace()
                result[key] = parseValue()
                skipWhitespace()
                if (peek('}')) { index++; return result }
                expect(',')
            }
        }

        private fun parseValue(): Any? = when {
            peek('{') -> JSONObject().also { nested ->
                // Parse nested JSON through a balanced substring so the same parser validates it.
                val start = index
                var depth = 0
                var inString = false
                var escaped = false
                while (index < source.length) {
                    val char = source[index++]
                    if (inString) {
                        if (escaped) escaped = false
                        else if (char == '\\') escaped = true
                        else if (char == '"') inString = false
                    } else {
                        if (char == '"') inString = true
                        else if (char == '{') depth++
                        else if (char == '}') {
                            depth--
                            if (depth == 0) break
                        }
                    }
                }
                if (depth != 0) fail("Unterminated nested object")
                val parsed = JSONObject(source.substring(start, index))
                parsed.values.forEach { (key, value) -> nested.put(key, value) }
            }
            peek('"') -> parseString()
            source.startsWith("null", index) -> { index += 4; null }
            source.startsWith("true", index) -> { index += 4; true }
            source.startsWith("false", index) -> { index += 5; false }
            else -> parseNumber()
        }

        private fun parseString(): String {
            expect('"')
            val out = StringBuilder()
            while (index < source.length) {
                val char = source[index++]
                when (char) {
                    '"' -> return out.toString()
                    '\\' -> {
                        if (index >= source.length) fail("Incomplete escape")
                        when (val escaped = source[index++]) {
                            '"', '\\', '/' -> out.append(escaped)
                            'n' -> out.append('\n')
                            'r' -> out.append('\r')
                            't' -> out.append('\t')
                            'b' -> out.append('\b')
                            'f' -> out.append('\u000c')
                            'u' -> {
                                if (index + 4 > source.length) fail("Incomplete unicode escape")
                                out.append(source.substring(index, index + 4).toInt(16).toChar())
                                index += 4
                            }
                            else -> fail("Invalid escape")
                        }
                    }
                    else -> out.append(char)
                }
            }
            fail("Unterminated string")
        }

        private fun parseNumber(): Long {
            val start = index
            if (peek('-')) index++
            while (index < source.length && source[index].isDigit()) index++
            if (start == index) fail("Expected JSON value")
            return source.substring(start, index).toLongOrNull() ?: fail("Invalid integer")
        }

        private fun skipWhitespace() { while (index < source.length && source[index].isWhitespace()) index++ }
        private fun peek(char: Char): Boolean = index < source.length && source[index] == char
        private fun expect(char: Char) { if (!peek(char)) fail("Expected '$char'"); index++ }
        private fun fail(message: String): Nothing = throw JSONException("$message at offset $index")
    }
}
