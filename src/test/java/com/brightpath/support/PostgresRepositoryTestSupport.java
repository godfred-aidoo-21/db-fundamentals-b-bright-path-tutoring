package com.brightpath.support;

import com.brightpath.repository.GuardianRepository;
import com.brightpath.repository.StudentRepository;

import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.postgresql.util.PSQLException;
import org.testcontainers.postgresql.PostgreSQLContainer;

import static org.junit.jupiter.api.Assertions.*;

/** A disposable PostgreSQL database per test class, with rollback after each test. */
public abstract class PostgresRepositoryTestSupport {
    private static PostgreSQLContainer database;
    protected Connection connection;
    protected StudentRepository students;
    protected GuardianRepository guardians;

    @BeforeAll
    protected static void initializeDatabase() throws Exception {
        database = new PostgreSQLContainer("postgres:17.12").withDatabaseName("bright_path_junit");
        database.start();
        try (Connection setup = openConnection();
             PreparedStatement schema = setup.prepareStatement(Files.readString(Path.of("sql", "schema.sql")))) {
            // pgjdbc supports multi-statement scripts, including dollar-quoted DO blocks.
            // Do not split on semicolons: that would break the schema's PL/pgSQL.
            schema.execute();
            try (PreparedStatement verification = setup.prepareStatement(
                    "SELECT (SELECT count(*) FROM information_schema.tables WHERE table_schema = 'bright_path' AND table_type = 'BASE TABLE'), "
                    + "to_regprocedure('bright_path.prepare_note()') IS NOT NULL, "
                    + "to_regclass('bright_path.charge_amount') IS NOT NULL, "
                    + "NOT has_function_privilege('bright_path_app', 'bright_path.import_enabled()', 'EXECUTE')");
                 ResultSet result = verification.executeQuery()) {
                assertTrue(result.next());
                assertEquals(15, result.getInt(1));
                assertTrue(result.getBoolean(2));
                assertTrue(result.getBoolean(3));
                assertTrue(result.getBoolean(4));
            }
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

    protected static void assertConstraint(SQLException error, String state, String constraint) {
        assertEquals(state, error.getSQLState());
        PSQLException postgresError = assertInstanceOf(PSQLException.class, error);
        assertNotNull(postgresError.getServerErrorMessage());
        assertEquals(constraint, postgresError.getServerErrorMessage().getConstraint());
    }

    protected static Connection openConnection() throws SQLException {
        return DriverManager.getConnection(database.getJdbcUrl(), database.getUsername(), database.getPassword());
    }
}
