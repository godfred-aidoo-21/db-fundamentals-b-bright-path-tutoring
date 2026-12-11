package com.brightpath.transaction;

import java.sql.Connection;
import java.sql.SQLException;

/** Runs a complete, repeatable unit of work on a caller-owned connection. */
public final class TransactionRunner {
    private TransactionRunner() { }

    @FunctionalInterface
    public interface Work<T> {
        T execute() throws SQLException;
    }

    /** Work may run again after rollback; publish external effects only after this returns. */
    public static <T> T run(Connection connection, int maxAttempts, Work<T> work) throws SQLException {
        if (maxAttempts < 1 || connection.getAutoCommit()) {
            throw new IllegalArgumentException("A positive attempt limit and auto-commit disabled are required.");
        }
        for (int attempt = 1; ; attempt++) {
            try {
                T result = work.execute();
                connection.commit();
                return result;
            } catch (SQLException | RuntimeException failure) {
                try {
                    connection.rollback();
                } catch (SQLException rollbackFailure) {
                    failure.addSuppressed(rollbackFailure);
                    throw failure;
                }
                boolean retryable = failure instanceof SQLException sqlFailure
                        && ("40001".equals(sqlFailure.getSQLState()) || "40P01".equals(sqlFailure.getSQLState()));
                if (!retryable || attempt == maxAttempts) {
                    throw failure;
                }
            }
        }
    }
}
