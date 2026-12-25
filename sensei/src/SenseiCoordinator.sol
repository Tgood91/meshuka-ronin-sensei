// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title SenseiCoordinator
/// @notice First ACP coordinator for Meshuka and Ronin.
///         Sensei records an epoch-review request. Ronin is the scheduled
///         stablecoin follower that produces the epoch record. Meshuka is the
///         ACP / ERC-8183 evaluator that judges a submitted record.
///
///         Sensei does not complete or reject jobs, does not execute swaps,
///         and is not an ERC-8004 identity NFT.
///
///         Nothing here is deployed.
contract SenseiCoordinator {
    enum ReviewStatus {
        None,
        Requested,
        Submitted,
        Closed
    }

    struct Review {
        uint256 id;
        uint256 epoch;
        uint256 chainId;
        bytes32 recordHash;
        address requester;
        address evaluator;
        ReviewStatus status;
        uint64 requestedAt;
    }

    uint256 public constant BASE_CHAIN_ID = 8453;
    uint256 public constant MONAD_CHAIN_ID = 143;
    uint256 public constant BNB_CHAIN_ID = 56;
    uint256 public constant EPOCHS_PER_DAY = 6;
    uint256 public constant BASE_SWAP_SIZE_CENTS = 10;

    bool public constant SWAPS_ENABLED = false;
    bool public constant BROADCAST_ENABLED = false;

    address public owner;
    address public meshukaEvaluator;
    uint256 public nextReviewId = 1;

    mapping(uint256 => Review) private _reviews;

    event MeshukaEvaluatorSet(address indexed evaluator);
    event EpochReviewRequested(
        uint256 indexed reviewId,
        uint256 indexed epoch,
        uint256 chainId,
        bytes32 recordHash,
        address indexed requester
    );
    event EpochRecordSubmitted(uint256 indexed reviewId, bytes32 recordHash, address indexed provider);
    event EpochReviewClosed(uint256 indexed reviewId);

    error NotOwner();
    error ZeroAddress();
    error BadEpoch();
    error BadChain();
    error EmptyRecord();
    error UnknownReview();
    error BadStatus();
    error EvaluatorUnset();

    constructor(address meshukaEvaluator_) {
        owner = msg.sender;
        if (meshukaEvaluator_ != address(0)) {
            meshukaEvaluator = meshukaEvaluator_;
            emit MeshukaEvaluatorSet(meshukaEvaluator_);
        }
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    function setMeshukaEvaluator(address evaluator) external onlyOwner {
        if (evaluator == address(0)) revert ZeroAddress();
        meshukaEvaluator = evaluator;
        emit MeshukaEvaluatorSet(evaluator);
    }

    /// @notice Open an ACP review request for one Ronin epoch record.
    /// @dev Epochs are 1 through 6. Chains are Base, Monad, and BNB Chain.
    function requestEpochReview(uint256 epoch, uint256 chainId, bytes32 recordHash) external returns (uint256 reviewId) {
        if (meshukaEvaluator == address(0)) revert EvaluatorUnset();
        if (epoch == 0 || epoch > EPOCHS_PER_DAY) revert BadEpoch();
        if (chainId != BASE_CHAIN_ID && chainId != MONAD_CHAIN_ID && chainId != BNB_CHAIN_ID) revert BadChain();
        if (recordHash == bytes32(0)) revert EmptyRecord();

        reviewId = nextReviewId++;
        _reviews[reviewId] = Review({
            id: reviewId,
            epoch: epoch,
            chainId: chainId,
            recordHash: recordHash,
            requester: msg.sender,
            evaluator: meshukaEvaluator,
            status: ReviewStatus.Requested,
            requestedAt: uint64(block.timestamp)
        });
        emit EpochReviewRequested(reviewId, epoch, chainId, recordHash, msg.sender);
    }

    /// @notice Provider submits the epoch record hash for a requested review.
    function submitEpochRecord(uint256 reviewId, bytes32 recordHash) external {
        Review storage review = _reviews[reviewId];
        if (review.status == ReviewStatus.None) revert UnknownReview();
        if (review.status != ReviewStatus.Requested) revert BadStatus();
        if (recordHash == bytes32(0)) revert EmptyRecord();
        review.recordHash = recordHash;
        review.status = ReviewStatus.Submitted;
        emit EpochRecordSubmitted(reviewId, recordHash, msg.sender);
    }

    /// @notice Close a submitted review after Meshuka has judged it off this contract.
    /// @dev Sensei does not call complete or reject. That stays with the evaluator.
    function closeReview(uint256 reviewId) external onlyOwner {
        Review storage review = _reviews[reviewId];
        if (review.status == ReviewStatus.None) revert UnknownReview();
        if (review.status != ReviewStatus.Submitted) revert BadStatus();
        review.status = ReviewStatus.Closed;
        emit EpochReviewClosed(reviewId);
    }

    function getReview(uint256 reviewId) external view returns (Review memory) {
        Review memory review = _reviews[reviewId];
        if (review.status == ReviewStatus.None) revert UnknownReview();
        return review;
    }
}
