// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IACPHook
/// @notice Normative ERC-8183 hook interface, copied from the public spec
///         (ethereum/ERCs ERCS/erc-8183.md). The spec names this interface
///         IACPHook. The erc-8183/base-contracts docs describe the same two
///         functions under the name IERC8183Hook. This project uses the
///         spec name IACPHook and does not add hook functions.
///
/// Local implementation for Stampede City / Calgary GTA. This is not the
/// missing attached ERC-XXXX v2 package.
interface IACPHook {
    function beforeAction(uint256 jobId, bytes4 selector, bytes calldata data) external;
    function afterAction(uint256 jobId, bytes4 selector, bytes calldata data) external;
}
