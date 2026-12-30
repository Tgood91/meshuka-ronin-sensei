// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IdentityRegistry} from "../src/IdentityRegistry.sol";

contract ERC1271Wallet {
    address public immutable signer;
    bytes4 private constant MAGIC = 0x1626ba7e;

    constructor(address signer_) {
        signer = signer_;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        (address recovered, bool ok) = _recover(hash, signature);
        if (ok && recovered == signer) return MAGIC;
        return 0xffffffff;
    }

    function _recover(bytes32 digest, bytes calldata signature) private pure returns (address, bool) {
        if (signature.length != 65) return (address(0), false);
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(signature.offset)
            s := calldataload(add(signature.offset, 32))
            v := byte(0, calldataload(add(signature.offset, 64)))
        }
        if (v < 27) v += 27;
        address recovered = ecrecover(digest, v, r, s);
        return (recovered, recovered != address(0));
    }
}

contract RejectingReceiver {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return 0xffffffff;
    }
}

contract AcceptingReceiver {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return 0x150b7a02;
    }
}

contract IdentityRegistryTest is Test {
    IdentityRegistry internal registry;

    address internal owner = address(0xA11CE);
    address internal other = address(0xB0B);
    address internal operator = address(0x0B0);
    uint256 internal walletKey = 0xBEEF;
    address internal wallet;

    bytes32 internal constant TYPEHASH =
        keccak256("AgentWalletSet(uint256 agentId,address newWallet,address owner,uint256 nonce,uint256 deadline)");
    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    string internal constant RONIN_URI = "registration/ronin.json";

    event Registered(uint256 indexed agentId, string agentURI, address indexed owner);
    event MetadataSet(
        uint256 indexed agentId, string indexed indexedMetadataKey, string metadataKey, bytes metadataValue
    );
    event URIUpdated(uint256 indexed agentId, string newURI, address indexed updatedBy);
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);

    function setUp() public {
        registry = new IdentityRegistry();
        wallet = vm.addr(walletKey);
        vm.warp(1_700_000_000);
    }

    function _entries(string memory key, bytes memory value)
        internal
        pure
        returns (IdentityRegistry.MetadataEntry[] memory entries)
    {
        entries = new IdentityRegistry.MetadataEntry[](1);
        entries[0] = IdentityRegistry.MetadataEntry({metadataKey: key, metadataValue: value});
    }

    function _digest(uint256 agentId, address newWallet, address agentOwner, uint256 deadline)
        internal
        view
        returns (bytes32)
    {
        bytes32 domain = keccak256(
            abi.encode(
                DOMAIN_TYPEHASH,
                keccak256(bytes("ERC8004IdentityRegistry")),
                keccak256(bytes("1")),
                block.chainid,
                address(registry)
            )
        );
        uint256 nonce = registry.walletNonces(agentId);
        bytes32 structHash = keccak256(abi.encode(TYPEHASH, agentId, newWallet, agentOwner, nonce, deadline));
        return keccak256(abi.encodePacked("\x19\x01", domain, structHash));
    }

    function _sign(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    // -----------------------------------------------------------------
    // Minting / registration
    // -----------------------------------------------------------------

    function test_RegisterWithoutURIMintsAgentZeroAndSetsWalletToOwner() public {
        vm.prank(owner);
        uint256 agentId = registry.register();

        assertEq(agentId, 0);
        assertEq(registry.ownerOf(agentId), owner);
        assertEq(registry.balanceOf(owner), 1);
        assertEq(registry.tokenURI(agentId), "");
        assertEq(registry.getAgentWallet(agentId), owner);
        assertEq(registry.nextAgentId(), 1);
    }

    function test_RegisterWithURIStoresRoninRegistrationPointer() public {
        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);

        assertEq(agentId, 0);
        assertEq(registry.ownerOf(agentId), owner);
        assertEq(registry.tokenURI(agentId), RONIN_URI);
        assertEq(registry.getAgentWallet(agentId), owner);
    }

    function test_RegisterWithMetadataStoresEntriesAndKeepsReservedWallet() public {
        IdentityRegistry.MetadataEntry[] memory metadata = _entries("role", bytes("stablecoin-cron"));

        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI, metadata);

        assertEq(registry.tokenURI(agentId), RONIN_URI);
        assertEq(registry.getMetadata(agentId, "role"), bytes("stablecoin-cron"));
        assertEq(registry.getAgentWallet(agentId), owner);
    }

    function test_RegisterEmitsRegisteredAndAgentWalletMetadata() public {
        vm.expectEmit(true, true, false, true, address(registry));
        emit Transfer(address(0), owner, 0);
        vm.expectEmit(true, true, false, true, address(registry));
        emit Registered(0, RONIN_URI, owner);
        vm.expectEmit(true, true, false, true, address(registry));
        emit MetadataSet(0, "agentWallet", "agentWallet", abi.encodePacked(owner));

        vm.prank(owner);
        registry.register(RONIN_URI);
    }

    function test_AgentIdsIncrement() public {
        vm.startPrank(owner);
        assertEq(registry.register(), 0);
        assertEq(registry.register("registration/ronin.json"), 1);
        assertEq(registry.register(), 2);
        vm.stopPrank();
        assertEq(registry.balanceOf(owner), 3);
        assertEq(registry.nextAgentId(), 3);
    }

    function test_RegisterRejectsReservedAgentWalletMetadata() public {
        IdentityRegistry.MetadataEntry[] memory metadata = _entries("agentWallet", abi.encodePacked(other));
        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.ReservedKey.selector);
        registry.register(RONIN_URI, metadata);
    }

    function test_SupportsERC721AndMetadataInterfaces() public view {
        assertTrue(registry.supportsInterface(0x01ffc9a7));
        assertTrue(registry.supportsInterface(0x80ac58cd));
        assertTrue(registry.supportsInterface(0x5b5e139f));
        assertFalse(registry.supportsInterface(0xffffffff));
        assertEq(registry.name(), "AgentIdentity");
        assertEq(registry.symbol(), "AGENT");
    }

    // -----------------------------------------------------------------
    // URI
    // -----------------------------------------------------------------

    function test_SetAgentURIUpdatesTokenURI() public {
        vm.prank(owner);
        uint256 agentId = registry.register();

        vm.expectEmit(true, true, false, true, address(registry));
        emit URIUpdated(agentId, RONIN_URI, owner);
        vm.prank(owner);
        registry.setAgentURI(agentId, RONIN_URI);

        assertEq(registry.tokenURI(agentId), RONIN_URI);
    }

    function test_ApprovedOperatorCanSetAgentURI() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        vm.prank(owner);
        registry.approve(operator, agentId);

        vm.prank(operator);
        registry.setAgentURI(agentId, RONIN_URI);
        assertEq(registry.tokenURI(agentId), RONIN_URI);
    }

    function test_StrangerCannotSetAgentURI() public {
        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);

        vm.prank(other);
        vm.expectRevert(IdentityRegistry.NotAuthorized.selector);
        registry.setAgentURI(agentId, "changed");
        assertEq(registry.tokenURI(agentId), RONIN_URI);
    }

    function test_TokenURIRevertsForUnknownAgent() public {
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistry.NonexistentAgent.selector, 7));
        registry.tokenURI(7);
    }

    // -----------------------------------------------------------------
    // Ownership and transfer
    // -----------------------------------------------------------------

    function test_OwnerCanTransferAgent() public {
        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);

        vm.prank(owner);
        registry.transferFrom(owner, other, agentId);

        assertEq(registry.ownerOf(agentId), other);
        assertEq(registry.balanceOf(owner), 0);
        assertEq(registry.balanceOf(other), 1);
        assertEq(registry.tokenURI(agentId), RONIN_URI);
    }

    function test_ApprovedAddressCanTransferAgent() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        vm.prank(owner);
        registry.approve(operator, agentId);

        vm.prank(operator);
        registry.transferFrom(owner, other, agentId);
        assertEq(registry.ownerOf(agentId), other);
        assertEq(registry.getApproved(agentId), address(0));
    }

    function test_OperatorApprovalCanTransferAgent() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        vm.prank(owner);
        registry.setApprovalForAll(operator, true);

        vm.prank(operator);
        registry.transferFrom(owner, other, agentId);
        assertEq(registry.ownerOf(agentId), other);
    }

    function test_StrangerCannotTransferAgent() public {
        vm.prank(owner);
        uint256 agentId = registry.register();

        vm.prank(other);
        vm.expectRevert(IdentityRegistry.NotAuthorized.selector);
        registry.transferFrom(owner, other, agentId);
        assertEq(registry.ownerOf(agentId), owner);
    }

    function test_SafeTransferToReceiver() public {
        AcceptingReceiver receiver = new AcceptingReceiver();
        vm.prank(owner);
        uint256 agentId = registry.register();

        vm.prank(owner);
        registry.safeTransferFrom(owner, address(receiver), agentId);
        assertEq(registry.ownerOf(agentId), address(receiver));
    }

    function test_SafeTransferRejectsNonReceiver() public {
        RejectingReceiver receiver = new RejectingReceiver();
        vm.prank(owner);
        uint256 agentId = registry.register();

        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.UnsafeRecipient.selector);
        registry.safeTransferFrom(owner, address(receiver), agentId);
        assertEq(registry.ownerOf(agentId), owner);
    }

    function test_NewOwnerCanUpdateURIAfterTransfer() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        vm.prank(owner);
        registry.transferFrom(owner, other, agentId);

        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.NotAuthorized.selector);
        registry.setAgentURI(agentId, "old-owner");

        vm.prank(other);
        registry.setAgentURI(agentId, RONIN_URI);
        assertEq(registry.tokenURI(agentId), RONIN_URI);
    }

    // -----------------------------------------------------------------
    // Agent wallet
    // -----------------------------------------------------------------

    function test_AgentWalletStartsAsOwner() public {
        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);
        assertEq(registry.getAgentWallet(agentId), owner);
        assertEq(registry.getMetadata(agentId, "agentWallet"), abi.encodePacked(owner));
    }

    function test_SetAgentWalletWithEIP712Signature() public {
        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);
        uint256 deadline = block.timestamp + 5 minutes;
        bytes memory signature = _sign(walletKey, _digest(agentId, wallet, owner, deadline));

        vm.prank(owner);
        registry.setAgentWallet(agentId, wallet, deadline, signature);

        assertEq(registry.getAgentWallet(agentId), wallet);
        assertEq(registry.ownerOf(agentId), owner);
    }

    function test_SetAgentWalletRejectsSignatureFromWrongKey() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        uint256 deadline = block.timestamp + 1 minutes;
        bytes memory signature = _sign(0xBAD, _digest(agentId, wallet, owner, deadline));

        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.InvalidWalletSig.selector);
        registry.setAgentWallet(agentId, wallet, deadline, signature);
        assertEq(registry.getAgentWallet(agentId), owner);
    }

    function test_SetAgentWalletRejectsExpiredDeadline() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        uint256 deadline = block.timestamp + 1 minutes;
        bytes memory signature = _sign(walletKey, _digest(agentId, wallet, owner, deadline));

        vm.warp(deadline + 1);
        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.Expired.selector);
        registry.setAgentWallet(agentId, wallet, deadline, signature);
    }

    function test_SetAgentWalletRejectsDeadlineTooFar() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        uint256 deadline = block.timestamp + 5 minutes + 1;
        bytes memory signature = _sign(walletKey, _digest(agentId, wallet, owner, deadline));

        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.DeadlineTooFar.selector);
        registry.setAgentWallet(agentId, wallet, deadline, signature);
    }

    function test_SetAgentWalletRejectsZeroWallet() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.BadWallet.selector);
        registry.setAgentWallet(agentId, address(0), block.timestamp + 1 minutes, "");
    }

    function test_StrangerCannotSetAgentWallet() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        uint256 deadline = block.timestamp + 1 minutes;
        bytes memory signature = _sign(walletKey, _digest(agentId, wallet, owner, deadline));

        vm.prank(other);
        vm.expectRevert(IdentityRegistry.NotAuthorized.selector);
        registry.setAgentWallet(agentId, wallet, deadline, signature);
    }

    function test_SetAgentWalletWithERC1271ContractWallet() public {
        uint256 signerKey = 0xC0FFEE;
        ERC1271Wallet contractWallet = new ERC1271Wallet(vm.addr(signerKey));

        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);
        uint256 deadline = block.timestamp + 2 minutes;
        bytes memory signature =
            _sign(signerKey, _digest(agentId, address(contractWallet), owner, deadline));

        vm.prank(owner);
        registry.setAgentWallet(agentId, address(contractWallet), deadline, signature);
        assertEq(registry.getAgentWallet(agentId), address(contractWallet));
    }

    function test_SetAgentWalletRejectsBadERC1271Signature() public {
        ERC1271Wallet contractWallet = new ERC1271Wallet(vm.addr(0xC0FFEE));

        vm.prank(owner);
        uint256 agentId = registry.register();
        uint256 deadline = block.timestamp + 2 minutes;
        bytes memory signature = _sign(0xBAD, _digest(agentId, address(contractWallet), owner, deadline));

        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.InvalidWalletSig.selector);
        registry.setAgentWallet(agentId, address(contractWallet), deadline, signature);
        assertEq(registry.getAgentWallet(agentId), owner);
    }

    function test_UnsetAgentWalletClearsWallet() public {
        vm.prank(owner);
        uint256 agentId = registry.register();

        vm.prank(owner);
        registry.unsetAgentWallet(agentId);
        assertEq(registry.getAgentWallet(agentId), address(0));
    }

    function test_TransferClearsAgentWallet() public {
        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);
        uint256 deadline = block.timestamp + 1 minutes;
        bytes memory signature = _sign(walletKey, _digest(agentId, wallet, owner, deadline));
        vm.prank(owner);
        registry.setAgentWallet(agentId, wallet, deadline, signature);
        assertEq(registry.getAgentWallet(agentId), wallet);

        vm.prank(owner);
        registry.transferFrom(owner, other, agentId);

        assertEq(registry.ownerOf(agentId), other);
        assertEq(registry.getAgentWallet(agentId), address(0));
    }

    function test_NewOwnerMustReverifyWalletAfterTransfer() public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        vm.prank(owner);
        registry.transferFrom(owner, other, agentId);
        assertEq(registry.getAgentWallet(agentId), address(0));

        uint256 deadline = block.timestamp + 1 minutes;
        // Signature is bound to the current owner, so the previous owner's digest does not apply.
        bytes memory oldOwnerDigestSig = _sign(walletKey, _digest(agentId, wallet, owner, deadline));
        vm.prank(other);
        vm.expectRevert(IdentityRegistry.InvalidWalletSig.selector);
        registry.setAgentWallet(agentId, wallet, deadline, oldOwnerDigestSig);

        bytes memory signature = _sign(walletKey, _digest(agentId, wallet, other, deadline));
        vm.prank(other);
        registry.setAgentWallet(agentId, wallet, deadline, signature);
        assertEq(registry.getAgentWallet(agentId), wallet);
    }

    function test_SetMetadataRejectsReservedAgentWalletKey() public {
        vm.prank(owner);
        uint256 agentId = registry.register();

        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.ReservedKey.selector);
        registry.setMetadata(agentId, "agentWallet", abi.encodePacked(other));
        assertEq(registry.getAgentWallet(agentId), owner);
    }

    function test_OwnerCanSetAndReadMetadata() public {
        vm.prank(owner);
        uint256 agentId = registry.register();

        vm.prank(owner);
        registry.setMetadata(agentId, "schedule", bytes("4h"));
        assertEq(registry.getMetadata(agentId, "schedule"), bytes("4h"));
    }

    function test_DomainSeparatorMatchesLocalEIP712Domain() public view {
        bytes32 expected = keccak256(
            abi.encode(
                DOMAIN_TYPEHASH,
                keccak256(bytes("ERC8004IdentityRegistry")),
                keccak256(bytes("1")),
                block.chainid,
                address(registry)
            )
        );
        assertEq(registry.DOMAIN_SEPARATOR(), expected);
    }

    function test_ZeroAddressIsNeverAuthorized() public {
        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);
        assertEq(registry.getApproved(agentId), address(0));

        vm.prank(address(0));
        vm.expectRevert(IdentityRegistry.NotAuthorized.selector);
        registry.setAgentURI(agentId, "hijacked");

        vm.prank(address(0));
        vm.expectRevert(IdentityRegistry.NotAuthorized.selector);
        registry.transferFrom(owner, other, agentId);
    }

    function test_WalletSignatureCannotBeReplayedAfterUnset() public {
        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);
        uint256 deadline = block.timestamp + 5 minutes;
        bytes memory sig = _sign(walletKey, _digest(agentId, wallet, owner, deadline));

        vm.prank(owner);
        registry.setAgentWallet(agentId, wallet, deadline, sig);
        assertEq(registry.getAgentWallet(agentId), wallet);
        assertEq(registry.walletNonces(agentId), 1);

        vm.prank(owner);
        registry.unsetAgentWallet(agentId);
        assertEq(registry.getAgentWallet(agentId), address(0));
        assertEq(registry.walletNonces(agentId), 2);

        vm.prank(owner);
        vm.expectRevert(IdentityRegistry.InvalidWalletSig.selector);
        registry.setAgentWallet(agentId, wallet, deadline, sig);

        bytes memory freshSig = _sign(walletKey, _digest(agentId, wallet, owner, deadline));
        vm.prank(owner);
        registry.setAgentWallet(agentId, wallet, deadline, freshSig);
        assertEq(registry.getAgentWallet(agentId), wallet);
    }

    // -----------------------------------------------------------------
    // Fuzz
    // -----------------------------------------------------------------

    function testFuzz_RegisterAssignsSequentialIds(uint8 count) public {
        vm.assume(count > 0 && count < 32);
        vm.startPrank(owner);
        for (uint256 i; i < count; i++) {
            assertEq(registry.register(RONIN_URI), i);
            assertEq(registry.getAgentWallet(i), owner);
            assertEq(registry.tokenURI(i), RONIN_URI);
        }
        vm.stopPrank();
        assertEq(registry.balanceOf(owner), count);
    }

    function testFuzz_TransferClearsWallet(address recipient) public {
        vm.assume(recipient != address(0) && recipient != owner);
        vm.assume(recipient.code.length == 0);

        vm.prank(owner);
        uint256 agentId = registry.register(RONIN_URI);

        vm.prank(owner);
        registry.transferFrom(owner, recipient, agentId);

        assertEq(registry.ownerOf(agentId), recipient);
        assertEq(registry.getAgentWallet(agentId), address(0));
        assertEq(registry.tokenURI(agentId), RONIN_URI);
    }

    function testFuzz_SetAgentURI(string calldata uri) public {
        vm.prank(owner);
        uint256 agentId = registry.register();
        vm.prank(owner);
        registry.setAgentURI(agentId, uri);
        assertEq(registry.tokenURI(agentId), uri);
    }
}
