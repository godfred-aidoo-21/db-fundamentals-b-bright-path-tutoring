package com.brightpath.demo;

import com.brightpath.config.ConnectionFactory;
import com.brightpath.model.Guardian;
import com.brightpath.model.GuardianInput;
import com.brightpath.model.Student;
import com.brightpath.model.StudentInput;
import com.brightpath.repository.GuardianRepository;
import com.brightpath.repository.StudentRepository;
import com.brightpath.transaction.TransactionRunner;

import java.io.PrintStream;
import java.sql.Connection;
import java.sql.SQLException;

/** Plain Java entry point exercising CRUD for both entities in one transaction. */
public final class Demo {
    private Demo() { }

    @FunctionalInterface
    interface ConnectionProvider {
        Connection open() throws SQLException;
    }

    public static void main(String[] args) {
        int status = run(System.out, System.err, ConnectionFactory::open);
        if (status != 0) {
            System.exit(status);
        }
    }

    static int run(PrintStream out, PrintStream err, ConnectionProvider provider) {
        try (Connection connection = provider.open()) {
            connection.setTransactionIsolation(Connection.TRANSACTION_SERIALIZABLE);
            connection.setAutoCommit(false);
            String progress = TransactionRunner.run(connection, 3, () -> performCrud(connection));
            out.print(progress);
            out.println("CRUD demo completed. Temporary student and guardian deleted; existing records preserved.");
            return 0;
        } catch (SQLException failure) {
            err.printf("Database operation failed (SQLSTATE %s). Check connection settings, permissions and input.%n",
                    failure.getSQLState() == null ? "unknown" : failure.getSQLState());
            return 1;
        } catch (IllegalArgumentException failure) {
            err.println("Configuration error: " + failure.getMessage());
            return 1;
        } catch (RuntimeException failure) {
            err.println("CRUD demo failed: " + failure.getMessage());
            return 1;
        }
    }

    private static String performCrud(Connection connection) throws SQLException {
        StringBuilder output = new StringBuilder();
        StudentRepository students = new StudentRepository(connection);
        GuardianRepository guardians = new GuardianRepository(connection);
        int initialStudents = students.findAll().size();
        int initialGuardians = guardians.findAll().size();

        Student student = students.create(new StudentInput("Demo student O'Neil", true));
        output.append("Created student: " + student).append(System.lineSeparator());
        output.append("Read student: " + students.findById(student.studentId()).orElseThrow()).append(System.lineSeparator());
        require(students.update(new Student(student.studentId(), "Updated demo student O'Neil", false)), "Student update");
        Student updatedStudent = students.findById(student.studentId()).orElseThrow();
        require(updatedStudent.fullName().equals("Updated demo student O'Neil") && !updatedStudent.active(), "Student read after update");
        output.append("Updated student: " + updatedStudent).append(System.lineSeparator());

        // A null phone is allowed when an email contact is provided.
        Guardian guardian = guardians.create(new GuardianInput("Demo guardian O'Neil", null, "demo.guardian@example.invalid", true));
        output.append("Created guardian: " + guardian).append(System.lineSeparator());
        output.append("Read guardian: " + guardians.findById(guardian.guardianId()).orElseThrow()).append(System.lineSeparator());
        require(guardians.update(new Guardian(guardian.guardianId(), "Updated demo guardian O'Neil", "0200000000", null, false)), "Guardian update");
        Guardian updatedGuardian = guardians.findById(guardian.guardianId()).orElseThrow();
        require(updatedGuardian.email() == null && "0200000000".equals(updatedGuardian.phone())
                && !updatedGuardian.active(), "Guardian read after update");
        output.append("Updated guardian: " + updatedGuardian).append(System.lineSeparator());

        require(students.delete(student.studentId()), "Student delete");
        require(guardians.delete(guardian.guardianId()), "Guardian delete");
        require(students.findById(student.studentId()).isEmpty(), "Student read after delete");
        require(guardians.findById(guardian.guardianId()).isEmpty(), "Guardian read after delete");
        require(!students.update(updatedStudent) && !students.delete(student.studentId()), "Missing student handling");
        require(!guardians.update(updatedGuardian) && !guardians.delete(guardian.guardianId()), "Missing guardian handling");
        require(students.findAll().size() == initialStudents && guardians.findAll().size() == initialGuardians,
                "Original record counts preserved");
        return output.toString();
    }

    private static void require(boolean success, String operation) {
        if (!success) {
            throw new IllegalStateException(operation + " did not complete as expected.");
        }
    }
}
