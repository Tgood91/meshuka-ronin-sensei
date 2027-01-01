// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {AcpKernel} from "../src/AcpKernel.sol";
import {DeployAcp} from "../script/DeployAcp.s.sol";
import {IERC8183} from "meshuka/interfaces/IERC8183.sol";
import {IERC8004Reputation} from "meshuka/interfaces/IERC8004.sol";
import {MeshukaEvaluator} from "meshuka/MeshukaEvaluator.sol";
import {MeshukaVerdictHook} from "meshuka/MeshukaVerdictHook.sol";
import {MockUSDC} from "meshuka/mocks/MockUSDC.sol";
import {SenseiCoordinator} from "sensei/SenseiCoordinator.sol";

/// @dev Mock USDC with the ERC-3009 call, using the same signed fields as real USDC.
contract MockUSDC3009 is MockUSDC, EIP712("USDC", "2") {
    bytes32 public constant RECEIVE_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    mapping(address => mapping(bytes32 => bool)) public authorizationState;

    function digest(address from, address to, uint256 value, uint256 start, uint256 end, bytes32 nonce)
        public
        view
        returns (bytes32)
    {
        return _hashTypedDataV4(keccak256(abi.encode(RECEIVE_TYPEHASH, from, to, value, start, end, nonce)));
    }

    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 start,
        uint256 end,
        bytes32 nonce,
        bytes calldata signature
    ) external {
        require(msg.sender == to, "caller must be the payee");
        require(block.timestamp > start && block.timestamp < end, "outside window");
        require(!authorizationState[from][nonce], "used");
        bytes32 h = digest(from, to, value, start, end, nonce);
        require(SignatureChecker.isValidSignatureNow(from, h, signature), "invalid signature");
        authorizationState[from][nonce] = true;
        _transfer(from, to, value);
    }
}

/// @dev Both ERC-8004 registries in one, with a switch to make writes fail.
contract MockRegistries {
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public getAgentWallet;
    mapping(uint256 => int128[]) internal _values;
    bool public broken;

    function getIdentityRegistry() external view returns (address) {
        return address(this);
    }

    function setAgentOwner(uint256 id, address owner) external {
        ownerOf[id] = owner;
    }

    function setBroken(bool value) external {
        broken = value;
    }

    function values(uint256 id) external view returns (int128[] memory) {
        return _values[id];
    }

    function giveFeedback(
        uint256 id,
        int128 value,
        uint8,
        string calldata,
        string calldata,
        string calldata,
        string calldata,
        bytes32
    ) external {
        require(!broken, "registry down");
        _values[id].push(value);
    }
}

contract AcpStandardsTest is Test {
    uint256 internal constant SIGNER_PK = 0xA11CE;
    uint256 internal constant CLIENT_PK = 0xC11E;
    uint256 internal constant DEPLOYER_PK = 0xDE9;
    uint256 internal constant BUDGET = 50_000;
    uint256 internal constant MAX_BUDGET = 10_000_000; // 10 USDC
    uint256 internal constant AGENT = 7;

    address internal ronin = address(0x2001);
    address internal treasury = address(0xC01D);
    address internal admin = address(0x5AFE);
    address internal operator = address(0x0901);
    address internal relayer = address(0x3E1A);
    address internal client;

    MockUSDC3009 internal usdc;
    MockRegistries internal registries;
    DeployAcp internal script;
    AcpKernel internal kernel;
    MeshukaEvaluator internal evaluator;
    MeshukaVerdictHook internal hook;
    SenseiCoordinator internal sensei;

    function setUp() public {
        vm.warp(1_800_000_000);
        client = vm.addr(CLIENT_PK);
        usdc = new MockUSDC3009();
        registries = new MockRegistries();
        script = new DeployAcp();

        DeployAcp.DeployedAcp memory d = script.deploy(_config());
        (kernel, evaluator, hook, sensei) = (d.kernel, d.evaluator, d.verdictHook, d.sensei);

        registries.setAgentOwner(AGENT, ronin);
        usdc.mint(address(sensei), 1_000_000_000);
        usdc.mint(client, 1_000_000_000);
    }

    function _config() internal view returns (DeployAcp.Config memory) {
        return DeployAcp.Config({
            deployerPk: DEPLOYER_PK,
            paymentToken: address(usdc),
            treasury: treasury,
            admin: admin,
            operator: operator,
            serverSigner: vm.addr(SIGNER_PK),
            roninProvider: ronin,
            maxBudget: MAX_BUDGET,
            reputation: address(registries)
        });
    }

    function _senseiJob(bytes32 record) internal returns (uint256 id) {
        vm.startPrank(operator);
        id = sensei.openEpochJob(1, 8453, record);
        sensei.fundEpochJob(id, BUDGET);
        vm.stopPrank();
    }

    function _submit(uint256 id, bytes32 record) internal {
        vm.prank(ronin);
        kernel.submit(id, record, "");
    }

    function _judge(uint256 id, uint8 decision) internal {
        (MeshukaEvaluator.Verdict memory v, bytes memory sig) = _signed(id, decision, BUDGET);
        evaluator.evaluate(v, sig);
    }

    function _signed(uint256 id, uint8 decision, uint256 amount)
        internal
        view
        returns (MeshukaEvaluator.Verdict memory v, bytes memory sig)
    {
        v = MeshukaEvaluator.Verdict({
            kernel: address(kernel),
            jobId: id,
            deliverable: kernel.getJob(id).deliverable,
            decision: decision,
            provider: ronin,
            player: address(0x3001),
            silverAmount: amount / 5000,
            microUsdcPerSilver: 5000,
            microUsdcAmount: amount,
            feeBps: 0,
            channel: 0,
            settlement: 0,
            nonce: id,
            idempotencyKey: bytes32(id),
            expiry: block.timestamp + 1 hours,
            chainId: block.chainid
        });
        (uint8 vv, bytes32 r, bytes32 s) = vm.sign(SIGNER_PK, evaluator.hashVerdict(v));
        sig = abi.encodePacked(r, s, vv);
    }

    /// @dev The README's MAX_BUDGET for a server that names one player on every epoch job.
    function test_fullDayOfEpochJobsForOnePlayerFitsAt5555000() public {
        uint256[3] memory chains = [sensei.BASE_CHAIN_ID(), sensei.MONAD_CHAIN_ID(), sensei.BNB_CHAIN_ID()];
        uint256 budget = 5_555_000;
        for (uint256 i; i < 18; i++) {
            uint256 id = _submittedEpochJob(i / 3 + 1, chains[i % 3], bytes32(i + 1), budget);
            (MeshukaEvaluator.Verdict memory v, bytes memory sig) = _signed(id, 1, budget);
            evaluator.evaluate(v, sig);
        }
        assertEq(usdc.balanceOf(ronin), 18 * budget);

        // 18 * 1,111 Silver leaves 2 of the 20,000, so a job for 3 more is refused.
        uint256 extra = _submittedEpochJob(1, chains[0], "extra", 3 * 5000);
        (MeshukaEvaluator.Verdict memory over, bytes memory overSig) = _signed(extra, 1, 3 * 5000);
        vm.expectRevert(abi.encodeWithSelector(MeshukaEvaluator.DailyCapExceeded.selector, 2));
        evaluator.evaluate(over, overSig);
    }

    /// @dev Sensei keeps its own copy of the price, so the two must never drift apart.
    function test_senseiBudgetStepIsOneSilverAndCanBePaid() public {
        uint256 step = sensei.BUDGET_STEP();
        assertEq(step, evaluator.MICRO_USDC_PER_SILVER());

        uint256 id = _submittedEpochJob(1, 8453, "one silver", step);
        (MeshukaEvaluator.Verdict memory v, bytes memory sig) = _signed(id, 1, step);
        evaluator.evaluate(v, sig);
        assertEq(usdc.balanceOf(ronin), step);
    }

    function _submittedEpochJob(uint256 epoch, uint256 chain, bytes32 record, uint256 budget)
        internal
        returns (uint256 id)
    {
        vm.startPrank(operator);
        id = sensei.openEpochJob(epoch, chain, record);
        sensei.fundEpochJob(id, budget);
        vm.stopPrank();
        _submit(id, record);
    }

    // ---- deploy script

    function test_deployHandsOwnershipDirectlyToAdminAndSplitsColdTreasury() public view {
        assertEq(evaluator.owner(), admin);
        assertEq(sensei.owner(), admin);
        assertEq(sensei.treasury(), treasury);
        assertEq(sensei.operator(), operator);
        assertEq(sensei.maxBudget(), MAX_BUDGET);
        assertEq(sensei.jobHook(), address(hook));
        assertEq(evaluator.allowedClient(), address(sensei));
        assertEq(hook.recordClient(), address(sensei));
    }

    function test_deploySupportsKeystoreAccountModeWithZeroPk() public {
        DeployAcp.Config memory c = _config();
        c.deployerPk = 0; // mimics `--account deployer` CLI signer
        DeployAcp.DeployedAcp memory d = script.deploy(c);
        assertEq(d.evaluator.owner(), admin);
        assertEq(d.sensei.owner(), admin);
        assertEq(d.sensei.treasury(), treasury);
        assertEq(d.sensei.jobHook(), address(d.verdictHook));
        assertEq(d.evaluator.allowedClient(), address(d.sensei));
    }

    function test_deployRefusesSharedRolesAndBadTokens() public {
        address deployer = vm.addr(DEPLOYER_PK);

        DeployAcp.Config memory c = _config();
        c.admin = c.treasury;
        vm.expectRevert("ADMIN_ADDRESS is TREASURY_ADDRESS");
        script.deploy(c);

        c = _config();
        c.admin = c.operator;
        vm.expectRevert("ADMIN_ADDRESS is OPERATOR_ADDRESS");
        script.deploy(c);

        c = _config();
        c.operator = c.treasury;
        vm.expectRevert("OPERATOR_ADDRESS is TREASURY_ADDRESS");
        script.deploy(c);

        c = _config();
        c.serverSigner = deployer;
        vm.expectRevert("SERVER_SIGNER is the deployer");
        script.deploy(c);

        c = _config();
        c.roninProvider = deployer;
        vm.expectRevert("RONIN_PROVIDER is the deployer");
        script.deploy(c);

        c = _config();
        c.admin = deployer;
        vm.expectRevert("ADMIN_ADDRESS is the deployer");
        script.deploy(c);

        c = _config();
        c.roninProvider = c.serverSigner;
        vm.expectRevert("SERVER_SIGNER is RONIN_PROVIDER");
        script.deploy(c);

        c = _config();
        c.operator = c.serverSigner;
        vm.expectRevert("OPERATOR_ADDRESS is SERVER_SIGNER");
        script.deploy(c);

        c = _config();
        c.operator = c.roninProvider;
        vm.expectRevert("OPERATOR_ADDRESS is RONIN_PROVIDER");
        script.deploy(c);

        c = _config();
        c.operator = deployer;
        vm.expectRevert("OPERATOR_ADDRESS is the deployer");
        script.deploy(c);

        c = _config();
        c.maxBudget = 0;
        vm.expectRevert("MAX_BUDGET out of range");
        script.deploy(c);

        c = _config();
        c.maxBudget = 100_000_001;
        vm.expectRevert("MAX_BUDGET out of range");
        script.deploy(c);

        c = _config();
        c.paymentToken = address(0xDEAD);
        vm.expectRevert("PAYMENT_TOKEN has no code on this chain");
        script.deploy(c);
    }

    function test_defaultsExistOnlyForBaseAndBaseSepolia() public view {
        (address usdc, address reputation, address identity) = script.defaults(8453);
        assertEq(usdc, 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913);
        assertEq(reputation, 0x8004BAa17C55a88189AE136b182e5fdA19dE9b63);
        assertEq(identity, 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432);

        (usdc, reputation, identity) = script.defaults(84532);
        assertEq(usdc, 0x036CbD53842c5426634e7929541eC2318f3dCF7e);
        assertEq(reputation, 0x8004B663056A597Dffe9eCcC1965A193B7388713);
        assertEq(identity, 0x8004A818BFB912233c491871b3d84c89A494BD9e);

        (usdc, reputation, identity) = script.defaults(1);
        assertEq(usdc, address(0));
        assertEq(reputation, address(0));
        assertEq(identity, address(0));
    }

    function test_deployRefusesAnotherIdentityRegistry() public {
        DeployAcp.Config memory c = _config(); // its registry is a mock, not the shared one
        uint256[2] memory chains = [uint256(8453), 84532];
        for (uint256 i; i < chains.length; i++) {
            vm.chainId(chains[i]);
            vm.expectRevert("REPUTATION_REGISTRY uses another identity registry");
            script.deploy(c);
        }
    }

    // ---- ERC-8183 job data

    function test_descriptionIsStored() public {
        uint256 id = kernel.createJob(ronin, client, block.timestamp + 1 days, "translate a page", address(0));
        assertEq(kernel.jobDescription(id), "translate a page");
    }

    function test_paymentAndRefundEvents() public {
        uint256 paid = _senseiJob("a");
        _submit(paid, "a");
        vm.expectEmit(address(kernel));
        emit AcpKernel.PaymentReleased(paid, ronin, BUDGET);
        _judge(paid, 1);

        uint256 rejected = _senseiJob("b");
        vm.expectEmit(address(kernel));
        emit AcpKernel.Refunded(rejected, address(sensei), BUDGET);
        _judge(rejected, 2);

        uint256 expired = _senseiJob("c");
        vm.warp(block.timestamp + 1 days);
        vm.expectEmit(address(kernel));
        emit AcpKernel.Refunded(expired, address(sensei), BUDGET);
        kernel.claimRefund(expired);
    }

    // ---- Sensei's expected record

    function test_wrongRecordCannotBeSubmittedAndCanBeCorrected() public {
        uint256 id = _senseiJob("expected");
        vm.prank(ronin);
        vm.expectRevert(abi.encodeWithSelector(MeshukaVerdictHook.WrongRecord.selector, bytes32("expected")));
        kernel.submit(id, "junk", "");
        _submit(id, "expected");
        assertTrue(sensei.deliverableMatches(id));
    }

    // ---- ERC-3009 funding

    function _clientJob() internal returns (uint256 id) {
        vm.startPrank(client);
        id = kernel.createJob(ronin, address(evaluator), block.timestamp + 1 days, "signed", address(0));
        kernel.setBudget(id, BUDGET, "");
        vm.stopPrank();
    }

    function _authorize(uint256 id, uint256 amount, bytes memory params) internal view returns (bytes memory) {
        bytes32 h = usdc.digest(
            client, address(kernel), amount, 0, block.timestamp + 1 hours, kernel.authorizationNonce(id, amount, params)
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(CLIENT_PK, h);
        return abi.encodePacked(r, s, v);
    }

    function test_anyoneCanRelayASignedFunding() public {
        uint256 id = _clientJob();
        bytes memory sig = _authorize(id, BUDGET, "");
        uint256 end = block.timestamp + 1 hours;
        vm.prank(relayer);
        kernel.fundWithAuthorization(id, BUDGET, "", 0, end, sig);
        assertEq(uint8(kernel.getJob(id).status), uint8(IERC8183.JobStatus.Funded));
        assertEq(usdc.balanceOf(address(kernel)), BUDGET);
        assertEq(usdc.allowance(client, address(kernel)), 0);

        vm.expectRevert(AcpKernel.WrongStatus.selector);
        kernel.fundWithAuthorization(id, BUDGET, "", 0, end, sig);
    }

    function test_signedFundingIsTiedToOneJobAmountAndHookData() public {
        uint256 id = _clientJob();
        uint256 other = _clientJob();
        bytes memory sig = _authorize(id, BUDGET, "");
        uint256 end = block.timestamp + 1 hours;

        vm.expectRevert("invalid signature");
        kernel.fundWithAuthorization(other, BUDGET, "", 0, end, sig);
        vm.expectRevert("invalid signature");
        kernel.fundWithAuthorization(id, BUDGET, "changed", 0, end, sig);

        vm.prank(ronin); // the provider raises the price after the client signed
        kernel.setBudget(id, BUDGET * 2, "");
        vm.expectRevert(AcpKernel.BudgetMismatch.selector);
        kernel.fundWithAuthorization(id, BUDGET, "", 0, end, sig);
        vm.expectRevert("invalid signature");
        kernel.fundWithAuthorization(id, BUDGET * 2, "", 0, end, sig);
    }

    // ---- ERC-8004 reputation

    function _linkAgent() internal {
        vm.prank(admin);
        hook.setAgent(ronin, AGENT);
    }

    function test_outcomesReachTheReputationRegistry() public {
        _linkAgent();
        uint256 good = _senseiJob("good");
        _submit(good, "good");
        _judge(good, 1);
        uint256 bad = _senseiJob("bad");
        _submit(bad, "bad");
        _judge(bad, 2);
        uint256 neverSubmitted = _senseiJob("early");
        _judge(neverSubmitted, 2);

        int128[] memory values = registries.values(AGENT);
        assertEq(values.length, 2);
        assertEq(values[0], int128(1));
        assertEq(values[1], int128(0));

        vm.expectRevert(MeshukaVerdictHook.NothingToRecord.selector);
        hook.recordOutcome(good);
        vm.expectRevert(MeshukaVerdictHook.NothingToRecord.selector);
        hook.recordOutcome(neverSubmitted);
    }

    function test_brokenRegistryNeverBlocksPaymentAndCanBeRetried() public {
        _linkAgent();
        registries.setBroken(true);
        uint256 id = _senseiJob("a");
        _submit(id, "a");
        _judge(id, 1);
        assertEq(usdc.balanceOf(ronin), BUDGET);
        assertFalse(hook.outcomeRecorded(id));

        registries.setBroken(false);
        hook.recordOutcome(id);
        assertEq(registries.values(AGENT).length, 1);
    }

    function test_onlyTheOwnerLinksAnAgentTheProviderControls() public {
        vm.expectRevert(MeshukaVerdictHook.NotEvaluatorOwner.selector);
        hook.setAgent(ronin, AGENT);
        registries.setAgentOwner(AGENT, relayer);
        vm.prank(admin);
        vm.expectRevert(MeshukaVerdictHook.NotAgentWallet.selector);
        hook.setAgent(ronin, AGENT);
    }

    function test_reputationAddressMustBeAContract() public {
        vm.expectRevert(MeshukaVerdictHook.BadReputationRegistry.selector);
        new MeshukaVerdictHook(kernel, evaluator, address(sensei), IERC8004Reputation(address(0xDEAD)));
    }
}

/// @dev Random walk over the kernel. This contract plays client, provider and evaluator.
contract KernelHandler is Test {
    AcpKernel public kernel;
    MockUSDC public usdc;

    constructor(AcpKernel kernel_, MockUSDC usdc_) {
        kernel = kernel_;
        usdc = usdc_;
        usdc_.mint(address(this), type(uint128).max);
        usdc_.approve(address(kernel_), type(uint256).max);
    }

    function open(uint256 budget) external {
        budget = bound(budget, 1, 1e12);
        uint256 id = kernel.createJob(address(this), address(this), block.timestamp + 1 days, "", address(0));
        kernel.setBudget(id, budget, "");
        kernel.fund(id, budget, "");
    }

    function step(uint256 id, uint8 action) external {
        if (kernel.jobCounter() == 0) return;
        id = bound(id, 1, kernel.jobCounter());
        action = action % 5;
        if (action == 0) try kernel.submit(id, "d", "") {} catch {}
        if (action == 1) try kernel.complete(id, "", "") {} catch {}
        if (action == 2) try kernel.reject(id, "", "") {} catch {}
        if (action == 3) try kernel.claimRefund(id) {} catch {}
        if (action == 4) vm.warp(block.timestamp + 5 hours);
    }
}

contract KernelInvariantTest is Test {
    AcpKernel internal kernel;
    MockUSDC internal usdc;

    function setUp() public {
        usdc = new MockUSDC();
        kernel = new AcpKernel(address(usdc));
        targetContract(address(new KernelHandler(kernel, usdc)));
    }

    /// The kernel always holds exactly the budgets of its live jobs.
    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 100
    function invariant_escrowEqualsLiveBudgets() public view {
        uint256 live;
        for (uint256 id = 1; id <= kernel.jobCounter(); id++) {
            IERC8183.Job memory job = kernel.getJob(id);
            if (job.status == IERC8183.JobStatus.Funded || job.status == IERC8183.JobStatus.Submitted) {
                live += job.budget;
            }
        }
        assertEq(usdc.balanceOf(address(kernel)), live);
    }
}
