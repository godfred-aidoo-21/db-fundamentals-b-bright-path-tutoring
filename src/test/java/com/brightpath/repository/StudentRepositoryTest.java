package com.brightpath.repository;

import com.brightpath.fixture.StudentGuardianFixture;
import com.brightpath.model.Guardian;
import com.brightpath.model.GuardianInput;
import com.brightpath.model.Student;
import com.brightpath.model.StudentInput;
import com.brightpath.support.PostgresRepositoryTestSupport;

import java.sql.SQLException;
import java.util.List;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class StudentRepositoryTest extends PostgresRepositoryTestSupport {
    @Test
    void createsAndReadsSqlLikeNamesAsLiteralText() throws SQLException {
        String name = "O'Neil'); DROP TABLE bright_path.student; --";
        Student created = students.create(new StudentInput(name, true));

        assertTrue(created.studentId() > 0);
        assertEquals(name, created.fullName());
        assertTrue(created.active());
        assertEquals(created, students.findById(created.studentId()).orElseThrow());
        assertEquals(List.of(created), students.findAll());
        assertFalse(connection.isClosed());
    }

    @Test
    void updatesNameAndActiveStatus() throws SQLException {
        Student created = students.create(new StudentInput("Original student", true));
        Student revised = new Student(created.studentId(), "Updated student", false);

        assertTrue(students.update(revised));
        assertEquals(revised, students.findById(created.studentId()).orElseThrow());
    }

    @Test
    void deletesAnUnusedStudent() throws SQLException {
        Student created = students.create(new StudentInput("Student to remove", true));

        assertTrue(students.delete(created.studentId()));
        assertTrue(students.findById(created.studentId()).isEmpty());
    }

    @Test
    void missingIdsReturnEmptyOrFalse() throws SQLException {
        assertTrue(students.findById(Long.MAX_VALUE).isEmpty());
        assertFalse(students.update(new Student(Long.MAX_VALUE, "Missing student", true)));
        assertFalse(students.delete(Long.MAX_VALUE));
    }

    @Test
    void listsStudentsInIdOrder() throws SQLException {
        Student first = students.create(new StudentInput("Zoe", true));
        Student second = students.create(new StudentInput("Abena", false));

        assertEquals(List.of(first, second), students.findAll());
    }

    @Test
    void rejectsBlankNames() {
        SQLException error = assertThrows(SQLException.class, () -> students.create(new StudentInput("   ", true)));
        assertConstraint(error, "23514", "student_full_name_check");
    }

    @Test
    void preventsDeletionOfAStudentWithAGuardianLink() throws SQLException {
        Student student = students.create(new StudentInput("Linked student", true));
        Guardian guardian = guardians.create(new GuardianInput("Linked guardian", "0200000000", null, true));
        StudentGuardianFixture.link(connection, student.studentId(), guardian.guardianId());

        SQLException error = assertThrows(SQLException.class, () -> students.delete(student.studentId()));
        assertEquals("23503", error.getSQLState());
    }

    @Test
    void allowsDeactivationOfAReferencedStudent() throws SQLException {
        Student student = students.create(new StudentInput("Linked student", true));
        Guardian guardian = guardians.create(new GuardianInput("Linked guardian", "0200000000", null, true));
        StudentGuardianFixture.link(connection, student.studentId(), guardian.guardianId());

        assertTrue(students.update(new Student(student.studentId(), student.fullName(), false)));
        assertFalse(students.findById(student.studentId()).orElseThrow().active());
    }

    @Test
    void callerCanRollBackChangesAcrossBothRepositories() throws SQLException {
        Student student = students.create(new StudentInput("Rollback student", true));
        Guardian guardian = guardians.create(new GuardianInput("Rollback guardian", null, "guardian@example.invalid", true));

        connection.rollback();

        assertTrue(students.findById(student.studentId()).isEmpty());
        assertTrue(guardians.findById(guardian.guardianId()).isEmpty());
    }

    @Test
    void unchangedUpdateStillReportsAMatchedRecord() throws SQLException {
        Student created = students.create(new StudentInput("Unchanged student", true));
        assertTrue(students.update(created));
        assertEquals(created, students.findById(created.studentId()).orElseThrow());
    }
}
