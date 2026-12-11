package com.brightpath.repository;

import com.brightpath.model.Guardian;
import com.brightpath.model.GuardianInput;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/** Uses a caller-owned connection and closes each statement and result set. */
public final class GuardianRepository {
    private final Connection connection;

    public GuardianRepository(Connection connection) {
        this.connection = connection;
    }

    public Guardian create(GuardianInput input) throws SQLException {
        String sql = "INSERT INTO bright_path.guardian (full_name, phone, email, active) VALUES (?, ?, ?, ?) RETURNING guardian_id, full_name, phone, email, active";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, input.fullName());
            statement.setString(2, input.phone());
            statement.setString(3, input.email());
            statement.setBoolean(4, input.active());
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) {
                    throw new SQLException("Creating the guardian returned no record.", "02000");
                }
                return map(result);
            }
        }
    }

    public Optional<Guardian> findById(long guardianId) throws SQLException {
        String sql = "SELECT guardian_id, full_name, phone, email, active FROM bright_path.guardian WHERE guardian_id = ?";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, guardianId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? Optional.of(map(result)) : Optional.empty();
            }
        }
    }

    public List<Guardian> findAll() throws SQLException {
        String sql = "SELECT guardian_id, full_name, phone, email, active FROM bright_path.guardian ORDER BY guardian_id";
        try (PreparedStatement statement = connection.prepareStatement(sql);
             ResultSet result = statement.executeQuery()) {
            List<Guardian> guardians = new ArrayList<>();
            while (result.next()) {
                guardians.add(map(result));
            }
            return List.copyOf(guardians);
        }
    }

    /** Returns true when an ID matches, including an update with unchanged values. */
    public boolean update(Guardian guardian) throws SQLException {
        String sql = "UPDATE bright_path.guardian SET full_name = ?, phone = ?, email = ?, active = ? WHERE guardian_id = ?";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, guardian.fullName());
            statement.setString(2, guardian.phone());
            statement.setString(3, guardian.email());
            statement.setBoolean(4, guardian.active());
            statement.setLong(5, guardian.guardianId());
            return statement.executeUpdate() == 1;
        }
    }

    /** Foreign keys protect guardians referenced by families or historical charges. */
    public boolean delete(long guardianId) throws SQLException {
        String sql = "DELETE FROM bright_path.guardian WHERE guardian_id = ?";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, guardianId);
            return statement.executeUpdate() == 1;
        }
    }

    private static Guardian map(ResultSet result) throws SQLException {
        return new Guardian(result.getLong("guardian_id"), result.getString("full_name"),
                result.getString("phone"), result.getString("email"), result.getBoolean("active"));
    }
}
