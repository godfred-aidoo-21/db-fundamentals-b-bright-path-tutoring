package com.brightpath.transaction;

import com.brightpath.model.Student;
import com.brightpath.model.StudentInput;
import com.brightpath.repository.StudentRepository;
import com.brightpath.support.PostgresRepositoryTestSupport;

import java.sql.Connection;
import java.sql.SQLException;
import java.util.concurrent.atomic.AtomicInteger;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class TransactionRunnerTest extends PostgresRepositoryTestSupport {
    @Test
    void retriesTheWholeTransactionAfterARealSerializationConflict() throws SQLException {
        Student fixture = students.create(new StudentInput("Original", true));
        connection.commit();
        try (Connection concurrent = openConnection()) {
            StudentRepository competingStudents = new StudentRepository(concurrent);
            try {
                AtomicInteger attempts = new AtomicInteger();
                String result = TransactionRunner.run(connection, 3, () -> {
                    int attempt = attempts.incrementAndGet();
                    Student snapshot = students.findById(fixture.studentId()).orElseThrow();
                    if (attempt == 1) {
                        // Commit a competing update after the first transaction reads its snapshot.
                        assertTrue(competingStudents.update(new Student(fixture.studentId(), "Competing update", true)));
                    } else {
                        assertEquals("Competing update", snapshot.fullName());
                    }
                    // PostgreSQL rejects the stale first attempt with SQLSTATE 40001.
                    assertTrue(students.update(new Student(fixture.studentId(), "Retried update", true)));
                    return "committed";
                });
                assertEquals("committed", result);
                assertEquals(2, attempts.get());
                assertEquals("Retried update", competingStudents.findById(fixture.studentId()).orElseThrow().fullName());
            } finally {
                connection.rollback();
                competingStudents.delete(fixture.studentId());
            }
        }
    }

    @Test
    void rollsBackWithoutRetryingAValidationFailure() throws SQLException {
        AtomicInteger attempts = new AtomicInteger();
        SQLException failure = assertThrows(SQLException.class, () -> TransactionRunner.run(connection, 3, () -> {
            attempts.incrementAndGet();
            return students.create(new StudentInput(" ", true));
        }));
        assertConstraint(failure, "23514", "student_full_name_check");
        assertEquals(1, attempts.get());
        assertTrue(students.findAll().isEmpty());
    }
}
