package com.brightpath.demo;

import com.brightpath.config.ConnectionFactory;
import com.brightpath.model.Guardian;
import com.brightpath.model.Student;
import com.brightpath.repository.GuardianRepository;
import com.brightpath.repository.StudentRepository;

import java.sql.Connection;
import java.sql.SQLException;

/** Plain Java entry point exercising CRUD for both entities in one transaction. */
public final class Demo {
    private Demo() { }

    public static void main(String[] args) throws SQLException {
        try (Connection connection = ConnectionFactory.open()) {
            connection.setTransactionIsolation(Connection.TRANSACTION_SERIALIZABLE);
            connection.setAutoCommit(false);
            try {
                StudentRepository students = new StudentRepository(connection);
                GuardianRepository guardians = new GuardianRepository(connection);
                int initialStudents = students.findAll().size();
                int initialGuardians = guardians.findAll().size();

                Student student = students.create("Demo student O'Neil", true);
                System.out.println("Created student: " + student);
                System.out.println("Read student: " + students.findById(student.studentId()).orElseThrow());
                require(students.update(new Student(student.studentId(), "Updated demo student O'Neil", false)), "Student update");
                Student updatedStudent = students.findById(student.studentId()).orElseThrow();
                require(updatedStudent.fullName().equals("Updated demo student O'Neil") && !updatedStudent.active(), "Student read after update");
                System.out.println("Updated student: " + updatedStudent);

                // A null phone is allowed when an email contact is provided.
                Guardian guardian = guardians.create("Demo guardian O'Neil", null, "demo.guardian@example.invalid", true);
                System.out.println("Created guardian: " + guardian);
                System.out.println("Read guardian: " + guardians.findById(guardian.guardianId()).orElseThrow());
                require(guardians.update(new Guardian(guardian.guardianId(), "Updated demo guardian O'Neil", "0200000000", null, false)), "Guardian update");
                Guardian updatedGuardian = guardians.findById(guardian.guardianId()).orElseThrow();
                require(updatedGuardian.email() == null && "0200000000".equals(updatedGuardian.phone())
                        && !updatedGuardian.active(), "Guardian read after update");
                System.out.println("Updated guardian: " + updatedGuardian);

                require(students.delete(student.studentId()), "Student delete");
                require(guardians.delete(guardian.guardianId()), "Guardian delete");
                require(students.findById(student.studentId()).isEmpty(), "Student read after delete");
                require(guardians.findById(guardian.guardianId()).isEmpty(), "Guardian read after delete");
                require(!students.update(updatedStudent) && !students.delete(student.studentId()), "Missing student handling");
                require(!guardians.update(updatedGuardian) && !guardians.delete(guardian.guardianId()), "Missing guardian handling");
                require(students.findAll().size() == initialStudents && guardians.findAll().size() == initialGuardians,
                        "Original record counts preserved");
                connection.commit();
                System.out.println("CRUD demo completed. Temporary student and guardian deleted; existing records preserved.");
            } catch (SQLException | RuntimeException failure) {
                try {
                    connection.rollback();
                } catch (SQLException rollbackFailure) {
                    failure.addSuppressed(rollbackFailure);
                }
                throw failure;
            }
        }
    }

    private static void require(boolean success, String operation) {
        if (!success) {
            throw new IllegalStateException(operation + " did not complete as expected.");
        }
    }
}
