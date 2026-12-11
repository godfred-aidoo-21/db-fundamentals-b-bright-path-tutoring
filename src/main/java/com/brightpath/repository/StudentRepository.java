package com.brightpath.repository;

import com.brightpath.model.Student;
import com.brightpath.model.StudentInput;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/** Uses a caller-owned connection so several operations can share a transaction. */
public final class StudentRepository {
    private final Connection connection;

    public StudentRepository(Connection connection) {
        this.connection = connection;
    }

    public Student create(StudentInput input) throws SQLException {
        String sql = "INSERT INTO bright_path.student (full_name, active) VALUES (?, ?) RETURNING student_id, full_name, active";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, input.fullName());
            statement.setBoolean(2, input.active());
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) {
                    throw new SQLException("Creating the student returned no record.", "02000");
                }
                return map(result);
            }
        }
    }

    public Optional<Student> findById(long studentId) throws SQLException {
        String sql = "SELECT student_id, full_name, active FROM bright_path.student WHERE student_id = ?";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, studentId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? Optional.of(map(result)) : Optional.empty();
            }
        }
    }

    public List<Student> findAll() throws SQLException {
        String sql = "SELECT student_id, full_name, active FROM bright_path.student ORDER BY student_id";
        try (PreparedStatement statement = connection.prepareStatement(sql);
             ResultSet result = statement.executeQuery()) {
            List<Student> students = new ArrayList<>();
            while (result.next()) {
                students.add(map(result));
            }
            return List.copyOf(students);
        }
    }

    /** Returns true when an ID matches, including an update with unchanged values. */
    public boolean update(Student student) throws SQLException {
        String sql = "UPDATE bright_path.student SET full_name = ?, active = ? WHERE student_id = ?";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, student.fullName());
            statement.setBoolean(2, student.active());
            statement.setLong(3, student.studentId());
            return statement.executeUpdate() == 1;
        }
    }

    /** Referenced students cannot be deleted. Deactivate them through update instead. */
    public boolean delete(long studentId) throws SQLException {
        String sql = "DELETE FROM bright_path.student WHERE student_id = ?";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, studentId);
            return statement.executeUpdate() == 1;
        }
    }

    private static Student map(ResultSet result) throws SQLException {
        return new Student(result.getLong("student_id"), result.getString("full_name"), result.getBoolean("active"));
    }
}
