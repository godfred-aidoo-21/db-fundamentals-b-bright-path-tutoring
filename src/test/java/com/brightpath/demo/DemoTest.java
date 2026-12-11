package com.brightpath.demo;

import com.brightpath.support.PostgresRepositoryTestSupport;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.concurrent.atomic.AtomicReference;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class DemoTest extends PostgresRepositoryTestSupport {
    @Test
    void completesCrudAndClosesItsConnection() throws SQLException {
        ByteArrayOutputStream output = new ByteArrayOutputStream();
        ByteArrayOutputStream errors = new ByteArrayOutputStream();
        AtomicReference<Connection> opened = new AtomicReference<>();
        int status = Demo.run(new PrintStream(output), new PrintStream(errors), () -> {
            Connection supplied = openConnection();
            opened.set(supplied);
            return supplied;
        });
        assertEquals(0, status);
        assertTrue(opened.get().isClosed());
        assertTrue(output.toString(StandardCharsets.UTF_8).contains("CRUD demo completed."));
        assertEquals("", errors.toString(StandardCharsets.UTF_8));
        assertTrue(students.findAll().isEmpty());
        assertTrue(guardians.findAll().isEmpty());
    }

    @Test
    void reportsConnectionFailureWithoutStackTraceOrConnectionSecrets() {
        ByteArrayOutputStream errors = new ByteArrayOutputStream();
        int status = Demo.run(new PrintStream(new ByteArrayOutputStream()), new PrintStream(errors), () -> {
            throw new SQLException("Sensitive connection details", "08001");
        });
        String message = errors.toString(StandardCharsets.UTF_8);
        assertEquals(1, status);
        assertTrue(message.contains("08001"));
        assertFalse(message.contains("Sensitive connection details"));
        assertFalse(message.contains("java.sql.SQLException"));
    }

    @Test
    void reportsMissingConfigurationWithANonzeroStatus() {
        ByteArrayOutputStream errors = new ByteArrayOutputStream();
        int status = Demo.run(new PrintStream(new ByteArrayOutputStream()), new PrintStream(errors), () -> {
            throw new IllegalArgumentException("Set DB_USER for the database connection.");
        });
        assertEquals(1, status);
        assertTrue(errors.toString(StandardCharsets.UTF_8).contains("Configuration error:"));
    }
}
