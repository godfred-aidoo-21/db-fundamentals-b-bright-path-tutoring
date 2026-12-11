package com.brightpath.fixture;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;

/** Builds only the relationship needed by repository deletion fixtures. */
public final class StudentGuardianFixture {
    private StudentGuardianFixture() { }

    public static void link(Connection connection, long studentId, long guardianId) throws SQLException {
        String sql = "INSERT INTO bright_path.student_guardian(student_id, guardian_id) VALUES (?, ?)";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, studentId);
            statement.setLong(2, guardianId);
            statement.executeUpdate();
        }
    }
}
