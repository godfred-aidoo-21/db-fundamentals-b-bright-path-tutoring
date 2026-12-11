package com.brightpath.support;

import com.brightpath.repository.GuardianRepository;
import com.brightpath.repository.StudentRepository;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.testcontainers.postgresql.PostgreSQLContainer;

import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.SQLException;

/** A disposable PostgreSQL database per test class, with rollback after each test. */
public abstract class PostgresRepositoryTestSupport {
    private static PostgreSQLContainer database;
    protected Connection connection;
    protected StudentRepository students;
    protected GuardianRepository guardians;

    @BeforeAll
    protected static void initializeDatabase() throws Exception {
        database = new PostgreSQLContainer("postgres:17").withDatabaseName("bright_path_junit");
        database.start();
        try (Connection setup = openConnection();
             PreparedStatement schema = setup.prepareStatement(Files.readString(Path.of("sql", "schema.sql")))) {
            schema.execute();
        } catch (Exception failure) {
            database.stop();
            throw failure;
        }
    }

    @BeforeEach
    protected void beginTransaction() throws SQLException {
        connection = openConnection();
        connection.setTransactionIsolation(Connection.TRANSACTION_SERIALIZABLE);
        connection.setAutoCommit(false);
        students = new StudentRepository(connection);
        guardians = new GuardianRepository(connection);
    }

    @AfterEach
    protected void rollbackAndClose() throws SQLException {
        if (connection != null) {
            try {
                connection.rollback();
            } finally {
                connection.close();
            }
        }
    }

    @AfterAll
    protected static void stopDatabase() {
        if (database != null) {
            database.stop();
        }
    }

    protected void link(long studentId, long guardianId) throws SQLException {
        String sql = "INSERT INTO bright_path.student_guardian(student_id, guardian_id) VALUES (?, ?)";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, studentId);
            statement.setLong(2, guardianId);
            statement.executeUpdate();
        }
    }

    private static Connection openConnection() throws SQLException {
        return DriverManager.getConnection(database.getJdbcUrl(), database.getUsername(), database.getPassword());
    }
}
