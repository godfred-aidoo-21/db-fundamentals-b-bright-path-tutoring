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

class GuardianRepositoryTest extends PostgresRepositoryTestSupport {
    @Test
    void createsAndReadsEmailOnlyContactWithAQuotedName() throws SQLException {
        Guardian created = guardians.create(new GuardianInput("Guardian O'Neil", null, "guardian@example.invalid", true));

        assertTrue(created.guardianId() > 0);
        assertNull(created.phone());
        assertEquals("guardian@example.invalid", created.email());
        assertEquals(created, guardians.findById(created.guardianId()).orElseThrow());
    }

    @Test
    void preservesLeadingZeroesInPhoneOnlyContact() throws SQLException {
        Guardian created = guardians.create(new GuardianInput("Phone contact", "0200111222", null, true));
        Guardian loaded = guardians.findById(created.guardianId()).orElseThrow();

        assertEquals("0200111222", loaded.phone());
        assertNull(loaded.email());
    }

    @Test
    void updatesContactDetailsNameAndActiveStatus() throws SQLException {
        Guardian created = guardians.create(new GuardianInput("Original guardian", "0200000000", null, true));
        Guardian revised = new Guardian(created.guardianId(), "Updated guardian", null, "updated@example.invalid", false);

        assertTrue(guardians.update(revised));
        assertEquals(revised, guardians.findById(created.guardianId()).orElseThrow());
    }

    @Test
    void deletesAnUnusedGuardian() throws SQLException {
        Guardian created = guardians.create(new GuardianInput("Guardian to remove", "0200000000", null, true));

        assertTrue(guardians.delete(created.guardianId()));
        assertTrue(guardians.findById(created.guardianId()).isEmpty());
    }

    @Test
    void missingIdsReturnEmptyOrFalse() throws SQLException {
        assertTrue(guardians.findById(Long.MAX_VALUE).isEmpty());
        assertFalse(guardians.update(new Guardian(Long.MAX_VALUE, "Missing guardian", "0200000000", null, true)));
        assertFalse(guardians.delete(Long.MAX_VALUE));
    }

    @Test
    void listsGuardiansInIdOrder() throws SQLException {
        Guardian first = guardians.create(new GuardianInput("Zoe", "0200000000", null, true));
        Guardian second = guardians.create(new GuardianInput("Abena", null, "abena@example.invalid", false));

        assertEquals(List.of(first, second), guardians.findAll());
    }

    @Test
    void rejectsCreatingAGuardianWithoutContactDetails() {
        SQLException error = assertThrows(SQLException.class, () -> guardians.create(new GuardianInput("No contact", null, null, true)));
        assertConstraint(error, "23514", "guardian_check");
    }

    @Test
    void rejectsRemovingTheLastContactMethod() throws SQLException {
        Guardian created = guardians.create(new GuardianInput("Contact required", "0200000000", null, true));

        SQLException error = assertThrows(SQLException.class, () -> guardians.update(
                new Guardian(created.guardianId(), created.fullName(), null, null, true)));
        assertConstraint(error, "23514", "guardian_check");
    }

    @Test
    void preventsDeletionOfAGuardianLinkedToAStudent() throws SQLException {
        Student student = students.create(new StudentInput("Linked student", true));
        Guardian guardian = guardians.create(new GuardianInput("Linked guardian", "0200000000", null, true));
        StudentGuardianFixture.link(connection, student.studentId(), guardian.guardianId());

        SQLException error = assertThrows(SQLException.class, () -> guardians.delete(guardian.guardianId()));
        assertEquals("23503", error.getSQLState());
    }

    @Test
    void unchangedUpdateStillReportsAMatchedRecord() throws SQLException {
        Guardian created = guardians.create(new GuardianInput("Unchanged guardian", "0200000000", null, true));
        assertTrue(guardians.update(created));
        assertEquals(created, guardians.findById(created.guardianId()).orElseThrow());
    }

    @Test
    void treatsSqlLikeContactValuesAsLiteralData() throws SQLException {
        Guardian created = guardians.create(new GuardianInput("O'Neil'); DROP TABLE bright_path.guardian; --",
                "0200'); DELETE FROM bright_path.guardian; --", "quote'@example.invalid", true));
        assertEquals(created, guardians.findById(created.guardianId()).orElseThrow());
        assertEquals(List.of(created), guardians.findAll());
    }
}
