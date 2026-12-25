// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IERC8183Client
/// @notice The ERC-8183 job-kernel calls Sensei uses as the job client.
///         Job struct and status order match Meshuka's local kernel
///         (meshuka/src/mocks/MockERC8183.sol) and the public ERC-8183 spec.
///
///         Sensei deliberately has no path that calls complete. The client may
///         call reject only while a job is Open; the kernel enforces that.
interface IERC8183Client {
    enum JobStatus {
        Open,
        Funded,
        Submitted,
        Completed,
        Rejected,
        Expired
    }

    struct Job {
        uint256 id;
        address client;
        address provider;
        address evaluator;
        address hook;
        uint256 budget;
        uint256 expiredAt;
        JobStatus status;
        bytes32 deliverable;
    }

    function createJob(
        address provider,
        address evaluator,
        uint256 expiredAt,
        string calldata description,
        address hook
    ) external returns (uint256 jobId);

    function setBudget(uint256 jobId, uint256 amount, bytes calldata optParams) external;

    function fund(uint256 jobId, uint256 expectedBudget, bytes calldata optParams) external;

    function reject(uint256 jobId, bytes32 reason, bytes calldata optParams) external;

    function getJob(uint256 jobId) external view returns (Job memory);
}

/// @notice Minimal ERC-20 surface used only to escrow the mock payment token in tests.
interface ISenseiPaymentToken {
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}
