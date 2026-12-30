// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title Ronin ERC-8004 Identity Registry
/// @notice Local ERC-721 identity registry following ERC-8004 Identity Registry behavior.
///         One token per agent. tokenId is agentId. tokenURI is agentURI.
///         This contract is the identity NFT registry for the agent named Ronin.
///         It is not the Meshuka evaluator and does not implement ACP or ERC-8183.
/// @dev Not deployed. No broadcast is part of this project.
contract IdentityRegistry {
    struct MetadataEntry {
        string metadataKey;
        bytes metadataValue;
    }

    string public constant name = "AgentIdentity";
    string public constant symbol = "AGENT";

    bytes32 private constant AGENT_WALLET_SET_TYPEHASH =
        keccak256("AgentWalletSet(uint256 agentId,address newWallet,address owner,uint256 nonce,uint256 deadline)");
    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant RESERVED_AGENT_WALLET_KEY_HASH = keccak256("agentWallet");
    bytes4 private constant ERC1271_MAGICVALUE = 0x1626ba7e;
    bytes4 private constant ERC721_RECEIVED = 0x150b7a02;
    uint256 private constant MAX_DEADLINE_DELAY = 5 minutes;

    uint256 private _lastId;

    mapping(uint256 => address) private _owners;
    mapping(address => uint256) private _balances;
    mapping(uint256 => address) private _tokenApprovals;
    mapping(address => mapping(address => bool)) private _operatorApprovals;
    mapping(uint256 => string) private _tokenURIs;
    mapping(uint256 => mapping(string => bytes)) private _metadata;
    mapping(uint256 => uint256) public walletNonces;

    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed approved, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);

    event Registered(uint256 indexed agentId, string agentURI, address indexed owner);
    event MetadataSet(
        uint256 indexed agentId, string indexed indexedMetadataKey, string metadataKey, bytes metadataValue
    );
    event URIUpdated(uint256 indexed agentId, string newURI, address indexed updatedBy);

    error NotAuthorized();
    error NonexistentAgent(uint256 agentId);
    error ReservedKey();
    error BadWallet();
    error Expired();
    error DeadlineTooFar();
    error InvalidWalletSig();
    error ZeroAddress();
    error WrongFrom();
    error UnsafeRecipient();

    // ---------------------------------------------------------------------
    // Registration
    // ---------------------------------------------------------------------

    function register() external returns (uint256 agentId) {
        agentId = _register(msg.sender, "");
    }

    function register(string memory agentURI) external returns (uint256 agentId) {
        agentId = _register(msg.sender, agentURI);
    }

    function register(string memory agentURI, MetadataEntry[] calldata metadata)
        external
        returns (uint256 agentId)
    {
        agentId = _register(msg.sender, agentURI);
        for (uint256 i; i < metadata.length; i++) {
            if (keccak256(bytes(metadata[i].metadataKey)) == RESERVED_AGENT_WALLET_KEY_HASH) revert ReservedKey();
            _metadata[agentId][metadata[i].metadataKey] = metadata[i].metadataValue;
            emit MetadataSet(agentId, metadata[i].metadataKey, metadata[i].metadataKey, metadata[i].metadataValue);
        }
    }

    function _register(address owner, string memory agentURI) private returns (uint256 agentId) {
        agentId = _lastId++;
        _mint(owner, agentId);
        if (bytes(agentURI).length != 0) {
            _tokenURIs[agentId] = agentURI;
        }
        _metadata[agentId]["agentWallet"] = abi.encodePacked(owner);
        emit Registered(agentId, agentURI, owner);
        emit MetadataSet(agentId, "agentWallet", "agentWallet", abi.encodePacked(owner));
    }

    /// @notice Next agentId that register() will assign. Starts at 0.
    function nextAgentId() external view returns (uint256) {
        return _lastId;
    }

    // ---------------------------------------------------------------------
    // Agent URI
    // ---------------------------------------------------------------------

    function setAgentURI(uint256 agentId, string calldata newURI) external {
        _requireAuthorized(agentId);
        _tokenURIs[agentId] = newURI;
        emit URIUpdated(agentId, newURI, msg.sender);
    }

    function tokenURI(uint256 agentId) public view returns (string memory) {
        _requireOwned(agentId);
        return _tokenURIs[agentId];
    }

    // ---------------------------------------------------------------------
    // Metadata and agent wallet
    // ---------------------------------------------------------------------

    function getMetadata(uint256 agentId, string memory metadataKey) external view returns (bytes memory) {
        _requireOwned(agentId);
        return _metadata[agentId][metadataKey];
    }

    function setMetadata(uint256 agentId, string memory metadataKey, bytes memory metadataValue) external {
        _requireAuthorized(agentId);
        if (keccak256(bytes(metadataKey)) == RESERVED_AGENT_WALLET_KEY_HASH) revert ReservedKey();
        _metadata[agentId][metadataKey] = metadataValue;
        emit MetadataSet(agentId, metadataKey, metadataKey, metadataValue);
    }

    function getAgentWallet(uint256 agentId) external view returns (address) {
        _requireOwned(agentId);
        bytes memory walletData = _metadata[agentId]["agentWallet"];
        if (walletData.length < 20) return address(0);
        return address(bytes20(walletData));
    }

    /// @notice Set the payment wallet. Caller must be the owner or an approved operator.
    ///         The new wallet must prove control with an EIP-712 signature (EOA) or ERC-1271 (contract).
    /// @dev Typed data: AgentWalletSet(uint256 agentId,address newWallet,address owner,uint256 nonce,uint256 deadline).
    ///      Domain: name "ERC8004IdentityRegistry", version "1". Deadline may be at most 5 minutes ahead.
    ///      The shared ERC-8004 registry signs the same struct without `nonce`, so signatures are not interchangeable.
    function setAgentWallet(uint256 agentId, address newWallet, uint256 deadline, bytes calldata signature) external {
        _requireAuthorized(agentId);
        if (newWallet == address(0)) revert BadWallet();
        if (block.timestamp > deadline) revert Expired();
        if (deadline > block.timestamp + MAX_DEADLINE_DELAY) revert DeadlineTooFar();

        address owner = _owners[agentId];
        uint256 nonce = walletNonces[agentId];
        bytes32 digest = _hashTypedData(
            keccak256(abi.encode(AGENT_WALLET_SET_TYPEHASH, agentId, newWallet, owner, nonce, deadline))
        );

        if (!_isValidWalletSignature(newWallet, digest, signature)) revert InvalidWalletSig();

        walletNonces[agentId] = nonce + 1;
        _metadata[agentId]["agentWallet"] = abi.encodePacked(newWallet);
        emit MetadataSet(agentId, "agentWallet", "agentWallet", abi.encodePacked(newWallet));
    }

    function unsetAgentWallet(uint256 agentId) external {
        _requireAuthorized(agentId);
        walletNonces[agentId]++;
        _metadata[agentId]["agentWallet"] = "";
        emit MetadataSet(agentId, "agentWallet", "agentWallet", "");
    }

    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparator();
    }

    function eip712Domain()
        external
        view
        returns (
            bytes1 fields,
            string memory domainName,
            string memory version,
            uint256 chainId,
            address verifyingContract,
            bytes32 salt,
            uint256[] memory extensions
        )
    {
        return (hex"0f", "ERC8004IdentityRegistry", "1", block.chainid, address(this), bytes32(0), new uint256[](0));
    }

    // ---------------------------------------------------------------------
    // ERC-721
    // ---------------------------------------------------------------------

    function balanceOf(address owner) external view returns (uint256) {
        if (owner == address(0)) revert ZeroAddress();
        return _balances[owner];
    }

    function ownerOf(uint256 agentId) public view returns (address owner) {
        owner = _owners[agentId];
        if (owner == address(0)) revert NonexistentAgent(agentId);
    }

    function approve(address to, uint256 agentId) external {
        address owner = ownerOf(agentId);
        if (msg.sender != owner && !_operatorApprovals[owner][msg.sender]) revert NotAuthorized();
        _tokenApprovals[agentId] = to;
        emit Approval(owner, to, agentId);
    }

    function getApproved(uint256 agentId) public view returns (address) {
        _requireOwned(agentId);
        return _tokenApprovals[agentId];
    }

    function setApprovalForAll(address operator, bool approved) external {
        if (operator == address(0)) revert ZeroAddress();
        _operatorApprovals[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    function isApprovedForAll(address owner, address operator) public view returns (bool) {
        return _operatorApprovals[owner][operator];
    }

    function transferFrom(address from, address to, uint256 agentId) public {
        _transfer(from, to, agentId);
    }

    function safeTransferFrom(address from, address to, uint256 agentId) external {
        safeTransferFrom(from, to, agentId, "");
    }

    function safeTransferFrom(address from, address to, uint256 agentId, bytes memory data) public {
        _transfer(from, to, agentId);
        if (to.code.length != 0) {
            (bool ok, bytes memory ret) =
                to.call(abi.encodeWithSelector(ERC721_RECEIVED, msg.sender, from, agentId, data));
            if (!ok || ret.length < 32 || abi.decode(ret, (bytes4)) != ERC721_RECEIVED) revert UnsafeRecipient();
        }
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 // ERC-165
            || interfaceId == 0x80ac58cd // ERC-721
            || interfaceId == 0x5b5e139f; // ERC-721 Metadata
    }

    function isAuthorizedOrOwner(address spender, uint256 agentId) external view returns (bool) {
        address owner = ownerOf(agentId);
        return _isAuthorized(owner, spender, agentId);
    }

    // ---------------------------------------------------------------------
    // Internal
    // ---------------------------------------------------------------------

    function _mint(address to, uint256 agentId) private {
        if (to == address(0)) revert ZeroAddress();
        _balances[to] += 1;
        _owners[agentId] = to;
        emit Transfer(address(0), to, agentId);
    }

    function _transfer(address from, address to, uint256 agentId) private {
        address owner = ownerOf(agentId);
        if (owner != from) revert WrongFrom();
        if (to == address(0)) revert ZeroAddress();
        if (!_isAuthorized(owner, msg.sender, agentId)) revert NotAuthorized();

        // Clear the verified payment wallet and invalidate prior wallet signatures before ownership change.
        // A transfer is not a mint, so this does not run at registration.
        delete _tokenApprovals[agentId];
        walletNonces[agentId]++;
        _metadata[agentId]["agentWallet"] = "";
        emit MetadataSet(agentId, "agentWallet", "agentWallet", "");

        _balances[from] -= 1;
        _balances[to] += 1;
        _owners[agentId] = to;
        emit Transfer(from, to, agentId);
    }

    function _isAuthorized(address owner, address spender, uint256 agentId) private view returns (bool) {
        if (spender == address(0)) return false;
        return spender == owner || _tokenApprovals[agentId] == spender || _operatorApprovals[owner][spender];
    }

    function _requireOwned(uint256 agentId) private view {
        if (_owners[agentId] == address(0)) revert NonexistentAgent(agentId);
    }

    function _requireAuthorized(uint256 agentId) private view {
        address owner = ownerOf(agentId);
        if (!_isAuthorized(owner, msg.sender, agentId)) revert NotAuthorized();
    }

    function _domainSeparator() private view returns (bytes32) {
        return keccak256(
            abi.encode(
                EIP712_DOMAIN_TYPEHASH,
                keccak256(bytes("ERC8004IdentityRegistry")),
                keccak256(bytes("1")),
                block.chainid,
                address(this)
            )
        );
    }

    function _hashTypedData(bytes32 structHash) private view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", _domainSeparator(), structHash));
    }

    function _isValidWalletSignature(address newWallet, bytes32 digest, bytes calldata signature)
        private
        view
        returns (bool)
    {
        if (signature.length == 65) {
            (address recovered, bool ok) = _tryRecover(digest, signature);
            if (ok && recovered == newWallet) return true;
        }
        if (newWallet.code.length == 0) return false;
        (bool success, bytes memory res) =
            newWallet.staticcall(abi.encodeWithSelector(ERC1271_MAGICVALUE, digest, signature));
        return success && res.length >= 32 && abi.decode(res, (bytes4)) == ERC1271_MAGICVALUE;
    }

    function _tryRecover(bytes32 digest, bytes calldata signature) private pure returns (address, bool) {
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(signature.offset)
            s := calldataload(add(signature.offset, 32))
            v := byte(0, calldataload(add(signature.offset, 64)))
        }
        if (v < 27) v += 27;
        if (v != 27 && v != 28) return (address(0), false);
        // Reject high-s malleability.
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
            return (address(0), false);
        }
        address recovered = ecrecover(digest, v, r, s);
        if (recovered == address(0)) return (address(0), false);
        return (recovered, true);
    }
}
