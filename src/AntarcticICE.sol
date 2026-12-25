// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./ObscuraPQC.sol";

/**
 * @title AntarcticICE (DAC) - Obscura Antarctica DAO
 * @notice Production DAO contract for Arbitrum One.
 *
 * Spec:
 * - OBS token: 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A (vault receive/hold/spend)
 * - PQC verifier (PqcHotsVerifier): 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588
 * - Robot admin (robot setup/update only): 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e
 * - 100 LP issued monthly to every member (no admin). LP expires at end of month if not used.
 * - 50 LP required to create a proposal. 1 LP = 1 vote.
 * - Bonding curve unlock: vault spending unlocked when OBS bonding curve DAI raised >= 5,000,000,000 DAI.
 *   Reads OBS totalDaiCollected() then daiReserve() via staticcall (real on-chain curve API).
 * - Hybrid PQC security: robot actions require msg.sender == roomieRobot (ECDSA) AND a PQC/WOTS proof
 *   verified on-chain against stored public key hash (external verifier + native ObscuraPQC fallback).
 * - setupRoomieRobotAndLock() callable immediately after deploy.
 * - Robot key update is revocable; revokeAndUpdatePermissions() makes contract immutable.
 * - Robot spending: 1 authorization per 60 days, project/milestone/tranche model, budget/completion enforced.
 * - Biometric templates never stored on-chain (only public key hash on chain; biometrics stay on MCU).
 */
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPqcHotsVerifier {
    function verify(bytes32 digest, bytes calldata signature, bytes32 publicKeyHash) external view returns (bool);
}

contract AntarcticICE {
    // --- Immutable spec constants ---
    address public constant OBS_TOKEN = 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A;
    address public constant OBS_ARBITRUM_ONE = OBS_TOKEN;
    address public constant PQC_VERIFIER = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;
    address public constant PQCHOTS_VERIFIER = PQC_VERIFIER;
    address public constant ROBOT_ADMIN = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;

    // --- Economics / governance ---
    uint256 public constant BONDING_CURVE_THRESHOLD_DAI = 5_000_000_000 * 1e18;
    uint256 public constant LP_MONTHLY_AMOUNT = 100 * 1e18;
    uint256 public constant PROPOSAL_COST_LP = 50 * 1e18;
    uint256 public constant EPOCH_SECONDS = 30 days;
    uint256 public constant BIMONTHLY_INTERVAL = 60 days;
    uint256 public constant MAX_BIMONTHLY_BPS = 1000; // 10% of OBS vault per 60-day period
    uint256 public constant BPS = 10_000;
    uint256 public constant VOTING_PERIOD = 7 days;
    uint256 public constant MIN_QUORUM_LP = 50 * 1e18;

    // --- State ---
    address public roomieRobot;
    bytes32 public robotPqcPublicKeyHash; // only public key hash on-chain (biometrics stay on MCU)
    bool public isImmutable;

    // member => joined
    mapping(address => bool) public memberStatus;
    uint256 public memberCount;

    // member => epoch => claimed
    mapping(address => mapping(uint256 => bool)) public monthlyClaimed;
    // member => epoch => LP balance (expires after epoch)
    mapping(address => mapping(uint256 => uint256)) public monthlyLpBalance;

    // Vault accounting (OBS held by this contract)
    uint256 public obsVaultBalance;

    // Robot spend throttling
    uint256 public lastAuthorizationTime;
    uint256 public periodSpent;
    uint256 public periodStart;

    // --- Projects / milestones (hardcoded rules, mathematical timeout) ---
    struct Project {
        string name;
        uint256 totalBudgetObs;
        uint256 spentObs;
        uint256 trancheCount;
        uint256 tranchesReleased;
        uint256 lastTrancheTime;
        bool completed;
    }

    uint256 public constant PROJECT_COUNT = 3;
    mapping(uint256 => Project) public projects;

    // --- Proposals ---
    struct Proposal {
        address proposer;
        uint256 projectId;
        uint256 obsAmount;
        address recipient;
        string description;
        uint256 epoch;
        uint256 deadline;
        uint256 yesVotes;
        uint256 noVotes;
        bool executed;
        uint256 costPaid;
    }
    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVoted;
    mapping(bytes32 => bool) public usedRobotAuthDigests;

    // --- Events ---
    event MemberJoined(address indexed member, uint256 timestamp);
    event MonthlyLPIssued(address indexed member, uint256 indexed epoch, uint256 amount);
    event ProposalCreated(uint256 indexed proposalId, address indexed proposer, uint256 indexed projectId, uint256 obsAmount, address recipient, string description, uint256 deadline, uint256 costPaid);
    event VoteCast(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight);
    event RoomieRobotSetup(address indexed robot, bytes32 pqcPublicKeyHash);
    event RoomiePqcKeyUpdated(bytes32 oldKeyHash, bytes32 newKeyHash);
    event PermissionsRevoked(address indexed admin);
    event VaultDeposit(address indexed token, address indexed from, uint256 amount);
    event ProjectTrancheReleased(uint256 indexed projectId, uint256 indexed proposalId, uint256 amount, address indexed recipient, uint256 trancheNumber, bytes32 robotAuthDigest);
    event ProjectCompleted(uint256 indexed projectId, uint256 timestamp);

    // --- Errors / modifiers ---
    modifier onlyRobotAdmin() {
        require(msg.sender == ROBOT_ADMIN, "Only robot admin");
        _;
    }

    modifier notImmutable() {
        require(!isImmutable, "Contract is immutable");
        _;
    }

    constructor() {
        // Hardcoded mission projects (defensive Antarctic ice protection)
        projects[1] = Project({
            name: "Protect Antarctic ice from warm ocean water (defensive interventions)",
            totalBudgetObs: 3_000_000_000 ether,
            spentObs: 0,
            trancheCount: 12,
            tranchesReleased: 0,
            lastTrancheTime: 0,
            completed: false
        });
        projects[2] = Project({
            name: "Protect large ice/glacier spots with defensive science from nuclear-blast/radiation/thermal-shock effects (no weaponization)",
            totalBudgetObs: 3_000_000_000 ether,
            spentObs: 0,
            trancheCount: 12,
            tranchesReleased: 0,
            lastTrancheTime: 0,
            completed: false
        });
        projects[3] = Project({
            name: "Cloud quantum computing sims by robots for Antarctic ice protection mission",
            totalBudgetObs: 3_000_000_000 ether,
            spentObs: 0,
            trancheCount: 12,
            tranchesReleased: 0,
            lastTrancheTime: 0,
            completed: false
        });
    }

    function getCurrentEpoch() public view returns (uint256) {
        return block.timestamp / EPOCH_SECONDS;
    }

    // --- Membership (no admin) ---
    function joinDAO() external {
        require(!memberStatus[msg.sender], "Already a member");
        memberStatus[msg.sender] = true;
        memberCount += 1;
        emit MemberJoined(msg.sender, block.timestamp);
        _claimMonthlyLP(msg.sender);
    }

    /// @notice Claim 100 LP for the current epoch. No admin required. Expires when epoch ends.
    function claimMonthlyLP() external {
        require(memberStatus[msg.sender], "Not a member");
        _claimMonthlyLP(msg.sender);
    }

    function _claimMonthlyLP(address member) internal {
        uint256 epoch = getCurrentEpoch();
        require(!monthlyClaimed[member][epoch], "Already claimed this epoch");
        monthlyClaimed[member][epoch] = true;
        monthlyLpBalance[member][epoch] = LP_MONTHLY_AMOUNT;
        emit MonthlyLPIssued(member, epoch, LP_MONTHLY_AMOUNT);
    }

    function getVotingWeight(address member) external view returns (uint256) {
        return monthlyLpBalance[member][getCurrentEpoch()];
    }

    // --- Governance (LP-gated, 1:1, tied to project/milestone spend) ---
    function createProposal(
        uint256 projectId,
        uint256 obsAmount,
        address recipient,
        string calldata description,
        uint256 durationDays
    ) external returns (uint256) {
        require(memberStatus[msg.sender], "Not a member");
        require(projectId > 0 && projectId <= PROJECT_COUNT, "Invalid project");
        Project storage proj = projects[projectId];
        require(!proj.completed, "Project completed");
        require(recipient != address(0), "recipient=0");
        require(obsAmount > 0, "amount=0");
        uint256 maxPerTranche = proj.totalBudgetObs / proj.trancheCount;
        require(obsAmount <= maxPerTranche, "Exceeds tranche cap");
        require(proj.spentObs + obsAmount <= proj.totalBudgetObs, "Exceeds project budget");
        require(bytes(description).length > 0, "Empty description");
        require(durationDays > 0 && durationDays <= 30, "Duration 1-30 days");

        uint256 epoch = getCurrentEpoch();
        uint256 bal = monthlyLpBalance[msg.sender][epoch];
        require(bal >= PROPOSAL_COST_LP, "Need 50 LP to propose");
        // burn/spend 50 LP for proposal (enforced by contract)
        monthlyLpBalance[msg.sender][epoch] = bal - PROPOSAL_COST_LP;

        uint256 id = proposalCount++;
        proposals[id] = Proposal({
            proposer: msg.sender,
            projectId: projectId,
            obsAmount: obsAmount,
            recipient: recipient,
            description: description,
            epoch: epoch,
            deadline: block.timestamp + (durationDays * 1 days),
            yesVotes: 0,
            noVotes: 0,
            executed: false,
            costPaid: PROPOSAL_COST_LP
        });
        emit ProposalCreated(id, msg.sender, projectId, obsAmount, recipient, description, proposals[id].deadline, PROPOSAL_COST_LP);
        return id;
    }

    function vote(uint256 proposalId, bool support) external {
        require(memberStatus[msg.sender], "Not a member");
        Proposal storage p = proposals[proposalId];
        require(p.proposer != address(0), "No proposal");
        require(block.timestamp <= p.deadline, "Voting ended");
        require(!hasVoted[proposalId][msg.sender], "Already voted");
        uint256 weight = monthlyLpBalance[msg.sender][p.epoch];
        require(weight > 0, "No LP weight for proposal epoch");
        hasVoted[proposalId][msg.sender] = true;
        if (support) p.yesVotes += weight;
        else p.noVotes += weight;
        emit VoteCast(proposalId, msg.sender, support, weight);
    }

    function proposalPassed(uint256 proposalId) public view returns (bool) {
        Proposal storage p = proposals[proposalId];
        if (p.proposer == address(0) || p.executed) return false;
        if (block.timestamp <= p.deadline) return false;
        uint256 totalVotes = p.yesVotes + p.noVotes;
        if (totalVotes < MIN_QUORUM_LP) return false;
        return p.yesVotes > p.noVotes;
    }
    // --- Vault / bonding curve (real OBS curve API) ---
    /// @notice Deposit OBS into the DAO vault (holds OBS until unlocked and robot-authorized spend).
    function depositOBS(uint256 amount) external {
        require(amount > 0, "Amount=0");
        require(IERC20(OBS_TOKEN).transferFrom(msg.sender, address(this), amount), "OBS transfer failed");
        obsVaultBalance += amount;
        emit VaultDeposit(OBS_TOKEN, msg.sender, amount);
    }

    /// @notice Reads real OBS bonding-curve DAI raised. Tries totalDaiCollected() then daiReserve().
    function obsBondingCurveDaiRaised() public view returns (uint256 raised) {
        // Try totalDaiCollected() (uint256)
        (bool ok, bytes memory ret) = OBS_TOKEN.staticcall(abi.encodeWithSignature("totalDaiCollected()"));
        if (ok && ret.length >= 32) {
            raised = abi.decode(ret, (uint256));
            if (raised > 0) return raised;
        }
        // Fallback: daiReserve() (uint256)
        (ok, ret) = OBS_TOKEN.staticcall(abi.encodeWithSignature("daiReserve()"));
        if (ok && ret.length >= 32) {
            raised = abi.decode(ret, (uint256));
        }
        return raised;
    }

    function fundsUnlocked() public view returns (bool) {
        return obsBondingCurveDaiRaised() >= BONDING_CURVE_THRESHOLD_DAI;
    }

    // --- Robot setup (admin only, callable immediately after deploy) ---
    function setupRoomieRobotAndLock(address robot, bytes32 pqcPublicKeyHash) external onlyRobotAdmin notImmutable {
        require(robot != address(0), "Robot=0");
        require(pqcPublicKeyHash != bytes32(0), "Key=0");
        roomieRobot = robot;
        robotPqcPublicKeyHash = pqcPublicKeyHash;
        emit RoomieRobotSetup(robot, pqcPublicKeyHash);
    }

    /// @notice Update robot PQC public key hash (biometric-gated key stays on MCU). Admin only, revocable.
    function updateRoomiePqcKey(bytes32 newPqcPublicKeyHash) external onlyRobotAdmin notImmutable {
        require(newPqcPublicKeyHash != bytes32(0), "Key=0");
        bytes32 old = robotPqcPublicKeyHash;
        robotPqcPublicKeyHash = newPqcPublicKeyHash;
        emit RoomiePqcKeyUpdated(old, newPqcPublicKeyHash);
    }

    /// @notice Spec-name alias.
    function updateRobotPqcKey(bytes32 newPqcPublicKeyHash) external onlyRobotAdmin notImmutable {
        require(newPqcPublicKeyHash != bytes32(0), "Key=0");
        bytes32 old = robotPqcPublicKeyHash;
        robotPqcPublicKeyHash = newPqcPublicKeyHash;
        emit RoomiePqcKeyUpdated(old, newPqcPublicKeyHash);
    }

    /// @notice Spec-name alias.
    function updateDaoPqcPublicKey(bytes32 newPqcPublicKeyHash) external onlyRobotAdmin notImmutable {
        require(newPqcPublicKeyHash != bytes32(0), "Key=0");
        bytes32 old = robotPqcPublicKeyHash;
        robotPqcPublicKeyHash = newPqcPublicKeyHash;
        emit RoomiePqcKeyUpdated(old, newPqcPublicKeyHash);
    }

    /// @notice Revoke update permissions forever. Makes contract immutable.
    function revokeAndUpdatePermissions() external onlyRobotAdmin notImmutable {
        isImmutable = true;
        emit PermissionsRevoked(msg.sender);
    }

    /// @notice Alias.
    function revokeRobotConfigUpdates() external onlyRobotAdmin notImmutable {
        isImmutable = true;
        emit PermissionsRevoked(msg.sender);
    }

    // --- Hybrid PQC + robot spend enforcement ---
    // Robot proves authorization with PQC signature over digest.
    // On-chain: require msg.sender == roomieRobot (ECDSA) AND PQC/WOTS+ verification (hybrid).
    function _verifyRobotPqc(bytes32 digest, bytes calldata pqcSignature) internal view returns (bool) {
        bytes32 pkHash = robotPqcPublicKeyHash;
        if (pkHash == bytes32(0)) return false;

        // (a) External PQC verifier staticcall (configured PqcHotsVerifier).
        (bool ok, bytes memory ret) = PQC_VERIFIER.staticcall(
            abi.encodeWithSignature("verify(bytes32,bytes,bytes32)", digest, pqcSignature, pkHash)
        );
        if (ok && ret.length >= 32) {
            if (abi.decode(ret, (bool))) return true;
        }

        // (b) On-chain native WOTS+ verification fallback (no insecure hash-commitment fallback).
        // Supports abi.encode(bytes32[67] sig, bytes32 seed)
        if (pqcSignature.length == 67 * 32 + 32) {
            (bytes32[67] memory sig, bytes32 seed) = abi.decode(pqcSignature, (bytes32[67], bytes32));
            return ObscuraPQC.verify(digest, sig, seed, pkHash);
        }
        // Supports abi.encode(bytes32[67] sig) with deterministic seed
        if (pqcSignature.length == 67 * 32) {
            bytes32[67] memory sig = abi.decode(pqcSignature, (bytes32[67]));
            bytes32 seed = keccak256(abi.encode(address(this), block.chainid, roomieRobot));
            return ObscuraPQC.verify(digest, sig, seed, pkHash);
        }
        return false;
    }

    function getRobotAuthDigest(uint256 proposalId) public view returns (bytes32) {
        Proposal storage p = proposals[proposalId];
        Project storage proj = projects[p.projectId];
        uint256 trancheNumber = proj.tranchesReleased + 1;
        return keccak256(abi.encode(
            block.chainid,
            address(this),
            proposalId,
            p.projectId,
            p.obsAmount,
            p.recipient,
            trancheNumber,
            lastAuthorizationTime,
            robotPqcPublicKeyHash
        ));
    }

    /// @notice Robot-authorized execution of an approved proposal tranche.
    /// Enforces: bonding curve unlock (real OBS curve), proposal passed, 1 auth/60 days,
    /// tranche budget cap, project completion, hybrid PQC (ECDSA + PQC).
    function executeProposalWithRobotAuth(uint256 proposalId, bytes calldata pqcSignature) external {
        require(msg.sender == roomieRobot, "Only robot");
        require(fundsUnlocked(), "Bonding curve not unlocked (5B DAI)");
        Proposal storage p = proposals[proposalId];
        require(p.proposer != address(0), "No proposal");
        require(!p.executed, "Already executed");
        require(proposalPassed(proposalId), "Proposal not passed");

        Project storage proj = projects[p.projectId];
        require(p.projectId > 0 && p.projectId <= PROJECT_COUNT, "Invalid project");
        require(!proj.completed, "Project completed");
        require(proj.tranchesReleased < proj.trancheCount, "All tranches released");

        // 60-day throttle (1 authorization per 2 months) - mathematical timeout
        require(
            lastAuthorizationTime == 0 || block.timestamp >= lastAuthorizationTime + BIMONTHLY_INTERVAL,
            "One auth per 60 days"
        );
        if (periodStart == 0 || block.timestamp >= periodStart + BIMONTHLY_INTERVAL) {
            periodStart = block.timestamp;
            periodSpent = 0;
        }
        require(periodSpent == 0, "Already authorized this period");

        uint256 amount = p.obsAmount;
        uint256 maxPerTranche = proj.totalBudgetObs / proj.trancheCount;
        require(amount <= maxPerTranche, "Exceeds tranche cap");
        require(proj.spentObs + amount <= proj.totalBudgetObs, "Exceeds project budget");
        require(amount <= obsVaultBalance, "Insufficient vault");

        uint256 maxSpend = (obsVaultBalance * MAX_BIMONTHLY_BPS) / BPS;
        require(amount <= maxSpend, "Exceeds 10% vault cap");

        bytes32 digest = getRobotAuthDigest(proposalId);
        require(!usedRobotAuthDigests[digest], "Digest already used");
        require(_verifyRobotPqc(digest, pqcSignature), "PQC verification failed");
        usedRobotAuthDigests[digest] = true;

        // Effects
        p.executed = true;
        lastAuthorizationTime = block.timestamp;
        periodSpent += amount;
        obsVaultBalance -= amount;
        proj.spentObs += amount;
        proj.tranchesReleased += 1;
        proj.lastTrancheTime = block.timestamp;
        if (proj.tranchesReleased >= proj.trancheCount || proj.spentObs >= proj.totalBudgetObs) {
            proj.completed = true;
            emit ProjectCompleted(p.projectId, block.timestamp);
        }

        require(IERC20(OBS_TOKEN).transfer(p.recipient, amount), "OBS transfer failed");
        emit ProjectTrancheReleased(p.projectId, proposalId, amount, p.recipient, proj.tranchesReleased, digest);
    }

    /// @notice Backward-compatible name; routes to proposal-gated execution.
    /// @dev Requires a valid proposalId in `nonce` position is NOT used; kept as explicit revert to prevent bypass.
    function authorizeBimonthlySpend(
        address,
        uint256,
        string calldata,
        uint256,
        bytes calldata
    ) external pure {
        revert("Use executeProposalWithRobotAuth(proposalId,pqcSignature)");
    }

    // --- Compatibility / views ---
    function members(address account) external view returns (bool) {
        return memberStatus[account];
    }

    function isMember(address account) external view returns (bool) {
        return memberStatus[account];
    }

    function getProject(uint256 projectId) external view returns (Project memory) {
        return projects[projectId];
    }
}
